extends Node3D
## Things that move: biters, cars, trains, robots, asteroids, other characters. The mod sends their
## positions every few ticks within the focus radius. Each is drawn on the game's own clock (the
## messages' tick), a little behind it, between its last two positions: steady motion, where
## chasing each new position made fast movers (robots, asteroids) lurch and stall.
## A mover missing from several frames in a row has left the area (or died) and is removed.
##
## Flying robots and walking creatures, hundreds at a time in a fight or over a busy base, are drawn
## on the GPU instead (mover_records.gd): when a new position of one arrives, its last few positions
## and the clock ticks it is drawn at each go into its record, and the shaders work out where it is
## each frame. Nothing is done for them here per frame; where one is drawn is worked out when
## something asks (position_of, robot_near). The rest (cars, trains, spidertrons, pods, characters),
## few and with parts moved by vehicle_anim.gd, are still moved here every frame on their nodes.

const ProtoDB := preload("res://scripts/world/protos.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const WireDecode := preload("res://scripts/net/wire_decode.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Creatures := preload("res://scripts/world/creatures.gd")
const CreatureModels := preload("res://scripts/world/creature_models.gd")
const Avatar := preload("res://scripts/player/avatar.gd")
const GameClock := preload("res://scripts/world/game_clock.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")
const VehiclePaint := preload("res://scripts/world/vehicle_paint.gd")
const RobotSwarm := preload("res://scripts/world/robot_swarm.gd")
const RobotItems := preload("res://scripts/world/robot_items.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const SpriteStandins := preload("res://scripts/world/sprite_standins.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const VehicleLights := preload("res://scripts/world/vehicle_lights.gd")
const Switches := preload("res://scripts/switches.gd")
const Helicopters := preload("res://scripts/world/helicopters.gd")
const Planes := preload("res://scripts/world/planes.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const WagonDoors := preload("res://scripts/world/wagon_doors.gd")
const TrainLights := preload("res://scripts/world/train_lights.gd")
const Wire := preload("res://scripts/util/wire.gd")

const MISSING_FRAMES := 3
const FOLLOW_RATE := 15.0
## A jump this far (tiles) between two positions is a teleport, not motion: no gliding across.
const TELEPORT := 12.0
## Tiles a tick, a little over the fastest train's (a locomotive's 1.2 with the best fuel's bonus).
const TRAIN_SPEED := 1.6
## Positions kept per mover, enough to cover a burst of late messages, and more while it is drawn
## further back than they reach.
const HISTORY := 8
const HISTORY_MAX := 48
## Longer than this between two positions is standing still, not a coarse update (Factorio moves a
## flying robot's reported position about every 20 ticks).
const STILL_TICKS := 40.0
const ENEMY_TYPES := ["unit", "spider-unit", "segmented-unit", "segment"]
## Flying robots get Factorio's drop shadow instead of a lit one: their model squashed flat on
## the ground, offset as their shadow sprites are (31.75, 19.75 px at scale 0.5 from the robot's
## position: 0.99 tiles east, 0.62 tiles down the screen, which is 0.83 tiles south on the ground).
const ROBOT_TYPES := {"logistic-robot": true, "construction-robot": true, "combat-robot": true, "capture-robot": true}
const SHADOW_OFFSET := Vector3(0.99, 0.0, 0.83)
const SHADOW_COLOR := Color(0.0, 0.0, 0.0, 0.45)
## Cells (tiles) of the grid robot_near and friendly_near look in.
const GRID := 8.0
## Simulated worker robots (`rb`): wire state & flag bits and client blend/sweep tuning.
const RB_FLY_TARGET := 0
const RB_FLY_DIR := 1
const RB_HOVER := 2
const RB_ORBIT := 3
const RB_FOLLOW := 4
const RB_CARGO := 8
const RB_LOW_E := 16
const RB_HAS_NEXT := 32
const RB_NEXT_CARGO := 64
const RB_WORKING := 128
const RB_CHARGING := 256
const RB_SNAP := 512
const RB_RETURNING := 1024
const RB_REPAIRING := 2048
const DOCK_HOVER_H := 2.35
const DOCK_HOVER_S := 0.22
const DOCK_DIVE_S := 0.28
const DOCK_MAX_DIST := 16.0
const DOCK_ARC_LIFT := 0.55
const DOCK_END_SCALE := 0.14
const MAX_DOCK_ANIMS := 48
const SIM_BLEND_DECAY := 8.0
const SIM_BLEND_MAX := 16.0
const SIM_EXPIRE_TICKS := 360.0
const SIM_GRID_SLICE := 128
## Creatures moved here (characters, and creatures whose model can't walk on the GPU) further than
## these from the focus are moved every second and every third frame (their walk is animated in the
## shader, so only their place steps).
const CREATURE_NEAR := 40.0
const CREATURE_FAR := 80.0
## GPU-drawn movers checked against the remote view's fog a frame (a slice of them, round and round).
const FOG_SLICE := 64
## Tiles a GPU-drawn robot can be drawn from its newest position (it is drawn about a step behind).
const DRAWN_SLACK := 3.0
## A card mover moving less than this a frame (tiles) stands still: its picture stops stepping.
const CARD_STILL := 0.002


class Mover:
	var unit := 0
	var node: Node3D
	var pick_r := -1.0  # pick_ray's bounding sphere radius (its box's half diagonal, grown), -1 not yet known
	var pick_c := Vector3.ZERO  # that box's centre, in the node's space
	var pick_kids := -1  # the node's child count when pick_r was measured
	var pick_frame := -1  # _frame when pick_r was measured
	var _nat: RefCounted = null
	var _target := Vector3.ZERO
	var target: Vector3:
		get:
			return _nat.mv_get_target(unit) if _nat != null else _target
		set(v):
			_target = v
			if _nat != null:
				_nat.mv_set_target(unit, v)
	var _yaw_goal := 0.0
	var yaw_goal: float:
		get:
			return float(_nat.mv_get_yaw_goal(unit)) if _nat != null else _yaw_goal
		set(v):
			_yaw_goal = v
			if _nat != null:
				_nat.mv_set_yaw_goal(unit, v)
	var _oriented := false
	var oriented: bool:
		get:
			return bool(_nat.mv_get_oriented(unit)) if _nat != null else _oriented
		set(v):
			_oriented = v
	var _last_orient := WireDecode.NO_ORIENTATION
	var last_orient: int:
		get:
			return int(_nat.mv_get_last_orient(unit)) if _nat != null else _last_orient
		set(v):
			_last_orient = v
	var missing := 0
	var enemy := false
	var robot := false
	var shadow: Node3D  # robots' drop shadow, or null
	## Drawn with the others of its kind (robot_swarm.gd), its node left empty; or null.
	var bot: RobotSwarm.Bot
	var type := ""  # its prototype's type
	var height := 0.0  # Visuals.flying_height of its type
	var on_rails := false  # rolling stock: drawn at the rails' height under it (elevated, ramps)
	var painted := false  # whether _paint has applied f3d_paint to this mover's MeshInstance3D(s)
	var painted_color := Color(1.0, 1.0, 1.0, 0.0)
	var rail_h := 0.0
	## Wheels (a car's, a train's axles): [MeshInstance3D, AnimPart, radius, steers, turn].
	var wheels: Array = []
	## Front fenders / steering linkages (`anim_steer_front`): [MeshInstance3D, AnimPart, gain, inverse].
	var steers: Array = []
	var steer := 0.0
	## A cargo wagon's doors (wagon_doors.gd of()), how far open they are and are going to be (0 to 1).
	var doors: Array = []
	var doors_at := 0.0
	var doors_goal := 0.0
	## Emissive headlight meshes (`anim_headlight`), lit in sync with VehicleLights.
	var headlight_meshes: Array[MeshInstance3D] = []
	## Its model's meshes lifted whole onto the hills from its origin (Creatures.mark_rigid; _lift_at).
	var lift_meshes: Array[GeometryInstance3D] = []
	var lift_at := Vector2.INF

	## A locomotive's headlights (Factorio's `front_light`: two cones 0.6 tiles either side).
	var headlights: Array[SpotLight3D] = []
	## A car's, tank's or spidertron's own lights (vehicle_lights.gd), or null.
	var lights: Node3D
	## Where its lights last saw it and when (seconds) it last moved: one driven by anybody lights.
	var light_seen := Vector3.INF
	var light_moved := -1.0e9

	var proto_id := 0
	var _fixed := Vector2i.ZERO  # the latest position as sent, for commands that name the mover
	var fixed: Vector2i:
		get:
			return _nat.mv_get_fixed(unit) if _nat != null else _fixed
		set(v):
			_fixed = v
	## The last few positions it moved to and their ticks, oldest first (messages can arrive in
	## bursts). Only changes are kept: Factorio moves robots' (and asteroids') reported position
	## about every 20 ticks, a tile at a time (2.1.23), though it draws them gliding.
	var _ticks: Array[float] = []
	var ticks: Array[float]:
		get:
			if _nat != null:
				var out: Array[float] = []
				for tv in _nat.mv_get_ticks(unit):
					out.append(float(tv))
				return out
			return _ticks
		set(v):
			_ticks = v
	var _spots: Array[Vector3] = []
	var spots: Array[Vector3]:
		get:
			if _nat != null:
				var out: Array[Vector3] = []
				for sv in _nat.mv_get_spots(unit):
					out.append(sv as Vector3)
				return out
			return _spots
		set(v):
			_spots = v
	## Ticks between its position changes, measured: 2 for a car, about 20 for a robot.
	var _key_gap := 2.0
	var key_gap: float:
		get:
			return float(_nat.mv_get_key_gap(unit)) if _nat != null else _key_gap
		set(v):
			_key_gap = v
	var _lag := -1.0  # ticks behind the clock it is drawn, eased (_process_movers)
	var lag: float:
		get:
			return float(_nat.mv_get_lag(unit)) if _nat != null else _lag
		set(v):
			_lag = v
	var _from := Vector3.ZERO  # the position before the newest (its direction of travel)
	var from: Vector3:
		get:
			return _nat.mv_get_from(unit) if _nat != null else _from
		set(v):
			_from = v
	var _to_tick := -1.0
	var to_tick: float:
		get:
			return float(_nat.mv_get_to_tick(unit)) if _nat != null else _to_tick
		set(v):
			_to_tick = v
			if _nat != null:
				_nat.mv_set_to_tick(unit, v)
	var fogged := false  # hidden by the remote view where no radar sees
	## Drawn by creatures.gd; `stagger` spreads far ones' updates over frames (_process_movers).
	var creature := false
	var stagger := 0
	## Its record (mover_records.gd) when the GPU draws it, else -1: its node isn't moved then.
	var slot := -1
	var rec_flags := 0  # its record's flags (BUILDER, ANIMATED, CARGO; HIDDEN is `fogged`)
	var kind := Vector4.ZERO  # its record's kind values (creatures: gait seed, radians a tile, bob scale)
	var _walked := 0.0  # tiles it walked to its newest position (creatures' gait)
	var walked: float:
		get:
			return float(_nat.mv_get_walked(unit)) if _nat != null else _walked
		set(v):
			_walked = v
	var recorded := false  # its record has been written (it has a position)
	var cell := Vector2i(1 << 30, 0)  # its cell in _robot_grid (GPU-drawn robots)
	## A mod's mover without a model: its own Factorio picture on a card (_update_card), or null.
	var card: MeshInstance3D
	var card_quarter := -1  # the direction (0-3, north first) its picture is of
	var card_generation := -1  # SpriteStandins.generation when it was picked
	var card_run := -1  # 1 while it moves (its frames step), 0 standing still, -1 not set yet
	## Client/GPU simulated worker robot (`rb`) leg state: evaluated without 20-tick limbo stalls.
	var sim := false
	var sim_state := 0
	var sim_flags := 0
	var sim_charging := false
	var sim_met := false  # its charging state was seen before: one met charging makes no sound of starting to
	var charge_fx := 0.0
	var sim_t0 := 0.0
	var sim_start := Vector2.ZERO
	var sim_home := Vector2.INF  # where it was first heard of or last stood, until a leg starts elsewhere
	var sim_end1 := Vector2.ZERO
	var sim_end2 := Vector2.ZERO
	var sim_t_arr1 := 0.0
	var sim_t_arr2 := 0.0
	var sim_speed := 0.05
	var sim_ori := 0.0
	var sim_follow_unit := 0
	var sim_heard_tick := 0.0
	var sim_orbit_r := 2.5
	var sim_orbit_rate := 0.0
	var sim_orbit_phase := 0.0
	var sim_err := Vector2.ZERO
	var sim_t_write := 0.0
	var sim_hover_still := 0.0
	## M1 (--mover-skip-still): a node mover that a whole frame left where it was, at its facing, on its rails'
	## height and pitch, its wheels unsteered: its node, rails, wheels, shadow and lift aren't worked out
	## again until something changes (_unsettle). `still_from`: the drawn tick from which _drawn_at stays put.
	var settled := false
	var still_from := 0.0
	## M1: the process frame before which rails changed near it may still answer from world.gd's old rail
	## grid (rebuilt at most every RAIL_REBUILD_FRAMES): it doesn't settle before then (perf-fix-r1).
	var rails_until := 0


## --mover-pick-all: scan GPU-drawn movers too in pick/pick_ray/units_of_type/set_night instead of _node_movers alone.
static var pick_node_movers := not (Switches.has("--mover-pick-all"))
## --mover-pick-sphere=off: every vehicle and wagon's pick box built (its meshes' boxes merged) and tested against
## the mouse's ray every frame, as before. On: a mover whose kept bounding sphere (its pick box's, grown by
## PICK_SPHERE_GROW and measured again when its children change or every PICK_SPHERE_FRAMES frames) the ray
## misses is skipped before that; the movers it can hit are tested as before, so the same one is picked.
static var pick_sphere := Switches.on("--mover-pick-sphere")
const PICK_SPHERE_GROW := 1.25
const PICK_SPHERE_FRAMES := 30
## Movers given the exact box test in pick_ray (tests).
var pick_box_tests := 0

var protos: ProtoDB:
	set(value):
		protos = value
		if robot_items != null:
			robot_items.protos = value
## Types that ride rails, drawn at the rails' height (elevated rails, ramps).
const ROLLING_STOCK := {"locomotive": true, "cargo-wagon": true, "fluid-wagon": true, "artillery-wagon": true,
	"infinity-cargo-wagon": true}
## The world mirror (world.gd), for the rails under rolling stock (rail_height). Untyped. Its
## entities_changed wakes the settled rolling stock over a chunk whose rails changed (M1).
var world:
	set(value):
		if world is Object and is_instance_valid(world) and world.has_signal("entities_changed") \
				and world.is_connected("entities_changed", _on_entities_changed):
			world.disconnect("entities_changed", _on_entities_changed)
		world = value
		if value is Object and value.has_signal("entities_changed"):
			value.connect("entities_changed", _on_entities_changed)
## The character the client controls is drawn by the avatar instead.
var puppet_unit := 0
## The vehicle that character sits in (Avatar.vehicle), or 0: its lights shine at night (N1).
var driven := 0
## Movers carrying vehicle lights: unit -> Mover.
var _lit := {}
## The remote view's coverage (remote_fog.gd), or null: movers where it doesn't see are hidden.
var fog: Node3D = null

var _movers := {}  # unit -> Mover
var _sim_movers := {}  # unit -> Mover (simulated worker robots driven by `rb`)
var _follow_movers := {}  # unit -> Mover (`FOLLOW` targets steered dynamically)
## The simulated robots' grid sweep's own copy of their state (RobotSweepNative, lt-main-trim step 2): told by
## _sim_put and the set_* calls next to each change of a field it reads.
var _sweep: RefCounted = _make_sweep()
## Entity properties overlay from ui_model.gd (robot flight speeds/energy multipliers).
var eprops := {}
var robot_speed_mult := 1.0
## Live character position updated by main.gd so `FOLLOW` toward puppet_unit tracks smoothly.
var avatar_pos := Vector3.ZERO
## Character avatar node (avatar.gd) for personal roboport docking height and back attach point.
var avatar: Avatar = null
## --robot-dock-anim=off restores instant vanish on personal construction robot return instead of hover + shrink.
static var dock_anim_default := Switches.on("--robot-dock-anim")
var dock_anim_enabled := dock_anim_default
var _docking: Array = []  # Array[DockAnim]


class DockAnim:
	var proto_id := 0
	var proto_name := ""
	var node: Node3D
	var shadow: Node3D
	var lift_meshes: Array[GeometryInstance3D] = []
	var thrusters: Array[MeshInstance3D] = []
	var owner_unit := 0
	var elapsed := 0.0
	var hover_dur := DOCK_HOVER_S
	var dive_dur := DOCK_DIVE_S
	var yaw := 0.0
	var start_pos := Vector3.ZERO
	var hover_pos := Vector3.ZERO
	var end_pos := Vector3.ZERO
## How many movers of each type there are (type -> count), so units_of_type() needn't go through
## every mover when there are none of that type (rockets.gd asks twice a frame).
var _type_counts := {}
var _gpu_type_counts := {}  # type -> count of movers currently on GPU records (m.slot >= 0)
## The movers moved here every frame (not drawn from a record): unit -> Mover.
var _node_movers := {}
## Records of the movers the GPU draws.
var records := MoverRecords.new()
## GPU-drawn robots by GRID cell of their newest position, kept as positions arrive: cell -> {Mover: true}.
var _robot_grid := {}
var _fogging := false
var _mist_revision := -1  # Check only creatures when the exploration mask changes, not the robot swarm.
var _fog_list: Array = []  # GPU-drawn movers' units, checked against the fog a slice a frame
var _fog_at := 0
## Pool locomotive SpotLight3Ds to nearest LOCO_LIGHT_POOL_MAX active locomotives (--loco-light-pool=off: 2 per train).
static var loco_light_pool_default := Switches.on("--loco-light-pool")
var loco_light_pool := loco_light_pool_default
const LOCO_LIGHT_POOL_MAX := 4
var _locos := {}  # unit -> Mover
var _loco_holders := {}  # unit -> Mover currently holding a pooled [left, right] pair
var _loco_free_pool: Array = []  # Array of [SpotLight3D, SpotLight3D]
var _loco_cands: Array = []  # reusable sort list for _update_loco_lights
static var _loco_cmp := func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0])
var _beam := 0.0  # how much the headlights show (Avatar.beam of the night)
var _frame_tick := -1
## The game's tick as the client reckons it, run on at the game's measured rate (game_clock.gd).
var clock := GameClock.new()
var _seen := {}
## Movers whose model is still being made on a worker thread (ModelLibrary.ready): unit -> true.
## They move about with nothing drawn and get their model (_dress) once it is ready.
var _waiting := {}
var _model_generation := -1
var _materials := {}  # proto id -> Material
var _shadow_material: ShaderMaterial
## Biters and spitters are drawn and animated together (creatures.gd); their nodes stay empty.
var creatures := Creatures.new()
## Vehicles' and robots' moving parts and glow (spidertron legs, robots, cargo pods, treads).
var vehicles := VehicleAnim.new()
## Flying robots, drawn together.
var robots := RobotSwarm.new()
## HelicopterRevival's helicopters: put at their altitude, their rotors turned (after every other move).
var helicopters := Helicopters.new()
## Mods' planes: put at a height while they fly.
var planes := Planes.new()
## Carried items held by flying worker robots (ItemCards with belt_base = -3).
var robot_items := RobotItems.new()
## Non-enemy movers moved here by GRID cell, built at most once a frame when asked (robot_near, friendly_near).
var _grid := {}
var _grid_frame := -1
var _frame := 0
## The last frame's _process time, microseconds (--robot-probe).
var process_usec := 0
## Movers whose model has arrived (ModelLibrary.generation) are dressed (their meshes, moving parts,
## shadows and cards made, robot batches made again on the new mesh) for at most this long a frame,
## at least one a frame: a join's robots and rolling stock all wait for the same few models, and
## dressing every one in the frame the model came was a 150-180 ms frame at -62,-26.
## --movers-dress-usec=N (1500; 0: all at once, as before).
static var dress_usec := 1500
## M1: node movers that stand still skip their per-frame work (Mover.settled); --mover-skip-still=off: every
## node mover worked out every frame, as before. Per layer (tests run both side by side).
static var skip_still_default := not Switches.has("--mover-skip-still=off")
var skip_still := skip_still_default
## world.gd RAIL_REBUILD_FRAMES + 1: how long rails changing near a parked train keep it awake (M1).
const RAILS_WAKE_FRAMES := 121
## How many settled node movers the last frame skipped (tests, probes).
var still_skipped := 0
## How close to its goal a settled mover's yaw, pitch and steering must be (radians).
const SETTLE_ANGLE := 0.0001
## P6b: an `mv` message's JSON records unpacked (deltas added) and an `rb` list's units listed by
## MoversNative.mv_unpack / rb_units in one call; `--native-movers-ingest=off`: the GDScript loops, as before.
## (`_update` / `_update_sim` keep their GDScript Mover state: only the message walk is native.) Per layer (tests).
static var native_ingest_default := not Switches.has("--native-movers-ingest=off")
var native_ingest := native_ingest_default
var _ing_nat: RefCounted
var _ing_nat_tried := false
## P6b: `_update_sim` runs within `sim_usec` a frame (--movers-sim-usec=<n>, 2,000; 0 = no limit); the records of
## a burst past it wait in _sim_queue, oldest message first, and run in the frames after. A robot not yet
## updated keeps flying its last leg (_eval_sim_pos_at goes on along it, then holds the leg's end), a new one
## shows when its record runs (<= a few frames). `--movers-sim-budget=off`: every record at once, as before.
static var sim_budget_default := not Switches.has("--movers-sim-budget=off")
static var sim_usec := 2000
var sim_budget := sim_budget_default
## No record waits longer than this many frames: a frame runs at least the waiting records / the frames left
## to the oldest message's limit (the budget grows with the backlog), so sustained overload gives steady frames
## and robots at most SIM_MAX_AGE frames behind, never a one-frame backlog.
const SIM_MAX_AGE := 4
var _sim_queue: Array = []  # [list, next index, k, frame queued, serial] per message
var _sim_queued := 0  # records waiting in _sim_queue
var _sim_serial := 0  # the last queued message's number
var _sim_removed := {}  # unit -> the _sim_serial when `g` removed it: older queued records of it are skipped
## Records that went to the queue (tests, probes).
var sim_deferred := 0
## How often chunks no train has needed are dropped from the native rail copy (frames).
const RAIL_PRUNE_FRAMES := 600
var _rail_nat: RefCounted  # this layer's own MoversNative (it holds the rail copy)
var _rail_nat_tried := false
var _mv_nat: RefCounted = null  # this layer's own MoversNative for bulk mv ingest
var _rail_known := {}  # chunk -> the _rail_grid Dictionary copied into _rail_nat
var _rail_used := {}  # chunk -> the frame a train last needed it
var _rail_pruned := 0
static var _dress_arg_read := false
var _to_dress := {}  # unit -> true: waiting movers whose model is ready, dressed within dress_usec a frame
## --movers-dress-new=all: a new mover whose model is ready is dressed as its `mv` record is read, however
## many come in one frame (as before). On (default): the new ones of a frame are dressed as they come
## while the frame's dressing (theirs and _dress_some's together) is under dress_usec; the rest wait in
## _to_dress and are dressed over the frames after, at least one a frame, so a burst (a join's first `mv`
## with every robot of the base, a big base coming into view) costs dress_usec a frame instead of one frame
## of all of them. Per layer (tests).
static var dress_new_budget_default := not Switches.has("--movers-dress-new=all")
var dress_new_budget := dress_new_budget_default
var _dressed_usec := 0  # this process frame's dressing so far (inline and _dress_some)
## How many new movers the last `mv` frames put off to _to_dress (tests, probes).
var dress_deferred := 0
## --movers-build-new=all: a mover first seen is made (its Mover, its node) as its `mv` record is read, however
## many come in one frame (as before). On (default): once the frame's budget (dress_usec, shared with the
## dressing) is spent, the rest of the frame's new movers are kept as their records (_pending: unit ->
## [proto, x, y, orientation, tick, frames missing]) and made from them over the frames after
## (_build_pending), each dressed as a new one is. A pending unit counts as seen (nothing is deleted or
## blinks); its record is replaced by a later one, and dropped as a mover is when its frames stop coming.
static var build_new_budget_default := not Switches.has("--movers-build-new=all")
var build_new_budget := build_new_budget_default
var _pending := {}  # unit -> [proto_id, x, y, orient, tick, missing]
var _building := false  # _build_pending running: _update makes the mover, whatever the budget
## How many new movers the last `mv` frames kept as records (tests, probes).
var build_deferred := 0
## --movers-presize=on: when a `mv` message leaves movers pending, the records store and the robot batches
## are given room for all of them at once (records.reserve, robots.reserve), one growth instead of a
## doubling at a time as they are made (a new records texture, every part's MultiMesh instance_count).
## Off (default): measured, the one growth lands in the `mv` frame (9.4 ms against 5.6) and the doublings
## stayed under that frame unloaded (10-37 ms only under load), so the longest frame was not better.
static var presize_default := Switches.has("--movers-presize=on")
## --train-paint=old: old multiply tint for rolling stock instead of chroma-masked paint (Q20).
static var old_train_paint := Switches.value("--train-paint") == "old"
var presize := presize_default
var _presized := 0  # how many pending the stores were given room for
var _refresh_due := false  # robots' batches still to be made again on a new mesh (robots.refresh)
var _frame_f := -1.0
var _stale_gap := 60.0
## Rolling stock unit -> player-set Color from `tr` messages (Q20).
var _stock_colors: Dictionary = {}
## Car, tank or spidertron unit -> its Color from `vc` (alpha 0: none), for the units the bridge named one for.
var _vehicle_colors: Dictionary = {}
const COLORS_KEPT := 500  # past this, those of vehicles that aren't here are forgotten
var _doors_open := {}  # rolling stock unit -> whether its train stands with open doors, from the last `tr`
var _doors_moving := {}  # unit -> Mover whose doors are on their way
var train_lights := TrainLights.new()  # red and blue lights at trains' ends, which headlights are out


func _init() -> void:
	_mv_nat = MoverRecords.new_store()


func _ready() -> void:
	creatures.name = "Creatures"
	add_child(creatures)
	vehicles.name = "VehicleAnim"
	add_child(vehicles)
	robots.name = "Robots"
	robots.vehicles = vehicles
	robots.records = records
	add_child(robots)
	robot_items.name = "RobotItems"
	robot_items.records = records
	robot_items.protos = protos
	add_child(robot_items)
	creatures.pose_source = records.state
	creatures.records = records
	creatures.stride_changed.connect(_on_stride_changed)


## Parses `tr` optional 8th element `cols` into `_stock_colors` and repaints any already-dressed
## rolling stock whose colour changed (Q20). Routed from `main.gd:_on_message` so preloading
## `movers.gd` in headless `-s` SceneTree tests never touches the `Bridge` autoload directly.
func handle_trains(msg: Dictionary) -> void:
	if WagonDoors.on:
		_hear_doors(Wire.array(msg.get("l")))
	for r in Wire.array(msg.get("l")):
		if not (r is Array) or r.size() < 8:
			continue
		var raw_units := Wire.array(r[6])
		var raw_cols := Wire.array(r[7])
		var n := mini(raw_units.size(), raw_cols.size())
		for i in n:
			var unit := int(raw_units[i])
			var packed := int(raw_cols[i])
			var had: bool = _stock_colors.has(unit)
			var col := Color8((packed >> 16) & 255, (packed >> 8) & 255, packed & 255) if packed >= 0 \
				else Color(1.0, 1.0, 1.0, 0.0)
			var changed: bool = not had or _stock_colors[unit] != col
			if changed:
				_stock_colors[unit] = col
			var m: Mover = _movers.get(unit)
			if m != null and m.on_rails and m.card == null and is_instance_valid(m.node) \
					and (changed or not m.painted or m.painted_color != col):
				_paint(unit, m)
	if TrainLights.on:
		train_lights.heard(Wire.array(msg.get("l")), _movers)


## Which wagons' doors open or shut, from `tr`. One first heard of stands as it is, without moving.
func _hear_doors(trains: Array) -> void:
	var now := {}
	for r in trains:
		if r is Array and r.size() >= 7:
			var open := WagonDoors.stands_open(str(r[1]))
			for unit in Wire.array(r[6]):
				now[int(unit)] = open
	for unit: int in now:
		var was: Variant = _doors_open.get(unit)
		if was == null or bool(was) != bool(now[unit]):
			var m: Mover = _movers.get(unit)
			if m != null and not m.doors.is_empty():
				_set_doors(m, now[unit], was == null)
	_doors_open = now


func _set_doors(m: Mover, open: bool, at_once: bool) -> void:
	m.doors_goal = 1.0 if open else 0.0
	if not at_once:
		_doors_moving[m.unit] = m
	elif m.doors_at != m.doors_goal:
		m.doors_at = m.doors_goal
		WagonDoors.place(m.doors, m.doors_at)


func _move_doors(delta: float) -> void:
	for m: Mover in _doors_moving.values():
		m.doors_at = WagonDoors.moved(m.doors, m.doors_at, m.doors_goal, delta)
		WagonDoors.place(m.doors, m.doors_at)
		if m.doors_at == m.doors_goal:
			_doors_moving.erase(m.unit)


## {t: "vc", l: [unit, 0xRRGGBB or -1, alpha 0-255, ...]}: vehicles whose colour is new or changed, and now and then
## all of them.
func handle_colors(msg: Dictionary) -> void:
	var l := Wire.array(msg.get("l"))
	var i := 0
	while i + 2 < l.size():
		var unit := int(l[i])
		var col := VehiclePaint.unpack(int(l[i + 1]), int(l[i + 2]))
		i += 3
		if _vehicle_colors.get(unit) == col:
			continue
		if _vehicle_colors.size() >= COLORS_KEPT:
			for old: int in _vehicle_colors.keys():
				if not _movers.has(old):
					_vehicle_colors.erase(old)
		_vehicle_colors[unit] = col
		var m: Mover = _movers.get(unit)
		if m != null and not _waiting.has(unit):
			_paint(unit, m)


func reset() -> void:
	_vehicle_colors.clear()
	for m in _movers.values():
		_free(m)
	_free_docking()
	_movers.clear()
	_sim_movers.clear()
	_sweep.clear()
	_sim_queue.clear()
	_sim_queued = 0
	_sim_removed.clear()
	_follow_movers.clear()
	_type_counts.clear()
	_gpu_type_counts.clear()
	_node_movers.clear()
	_robot_grid.clear()
	_fog_list.clear()
	_mist_revision = -1
	_locos.clear()
	_loco_holders.clear()
	for pair_var in _loco_free_pool:
		for h: SpotLight3D in (pair_var as Array):
			if is_instance_valid(h):
				h.visible = false
	_seen.clear()
	_waiting.clear()
	_lit.clear()
	_to_dress.clear()
	_pending.clear()
	_stock_colors.clear()
	_doors_open.clear()
	_doors_moving.clear()
	train_lights.clear()
	_presized = 0
	_refresh_due = false
	_frame_tick = -1
	_frame_f = -1.0
	_stale_gap = 60.0
	clock = GameClock.new()
	creatures.clear()
	vehicles.reset()
	helicopters.clear()
	planes.clear()
	robots.clear()
	robot_items.reset()
	_grid.clear()
	_rail_known.clear()
	_rail_used.clear()
	if _rail_nat != null:
		_rail_nat.call("clear_rails")
	if _mv_nat != null:
		_mv_nat.mv_clear()


func count() -> int:
	return _movers.size()


func _notification(what: int) -> void:
	# Robots' nodes are kept out of the tree (_dress), so nothing else frees them.
	if what == NOTIFICATION_PREDELETE:
		for m: Mover in _movers.values():
			if is_instance_valid(m.node) and not m.node.is_inside_tree():
				m.node.free()
		for pair_var in _loco_free_pool:
			for h: SpotLight3D in (pair_var as Array):
				if is_instance_valid(h) and not h.is_inside_tree():
					h.free()
		_loco_free_pool.clear()
		_free_docking()


## Movers still waiting for their model (--robot-probe waits for none).
func waiting() -> int:
	return _waiting.size() + _pending.size()


## One part of a frame: {t: "mv", k: tick, part, parts, l: [[unit, proto, x, y, orientation?], ...]}, or
## from a binary frame (wire_decode.gd) `l` packed, WireDecode.MV_STRIDE numbers a record (orientation -1: none).
func handle(msg: Dictionary) -> void:
	var k := int(msg.get("k", 0))
	if k != _frame_tick:
		_end_frame()
		_frame_tick = k
	# p: the ticks until the next update, longer while the mod is slowed down (`rate`).
	clock.heard(k, float(msg.get("p", 0)))
	_frame_f = float(_frame_tick)
	_stale_gap = maxf(60.0, clock.gap * 4.0)
	var list = msg.get("l")
	var packed := WireDecode.packed(list)
	if not packed and not (list is Array):
		return
	var deltas := false if packed else (int(msg.get("z", 0)) == 1)
	if native_ingest and _mv_nat != null:
		_ingest_native(list, deltas)
		_presize_pending()
		return
	if packed:
		_handle_packed(list)
		return
	# z = 1: a record's first four numbers are the differences from the record before it.
	var ing := _unpack_native()
	if ing != null:
		var flat: PackedInt64Array = ing.mv_unpack(list, deltas)
		var fi := 0
		var fn := flat.size() - 4
		while fi < fn:
			_update(flat[fi], flat[fi + 1], flat[fi + 2], flat[fi + 3], flat[fi + 4])
			fi += 5
		_presize_pending()
		return
	var unit := 0
	var proto := 0
	var x := 0
	var y := 0
	for rec in list:
		if rec is Array and rec.size() >= 4:
			var r: Array = rec
			if deltas:
				unit += int(r[0])
				proto += int(r[1])
				x += int(r[2])
				y += int(r[3])
			else:
				unit = int(r[0])
				proto = int(r[1])
				x = int(r[2])
				y = int(r[3])
			_update(unit, proto, x, y, int(r[4]) if r.size() >= 5 else WireDecode.NO_ORIENTATION)
	_presize_pending()


func _ingest_native(list: Variant, deltas: bool) -> void:
	var tick := _frame_f if _frame_f >= 0.0 else float(_frame_tick)
	var res: Array = _mv_nat.mv_ingest(list, deltas, puppet_unit, tick, _stale_gap,
		clock.tick, clock.gap, clock.gap_goal(), clock.ease, GameClock.DELAY_SENDS,
		TELEPORT, TRAIN_SPEED, STILL_TICKS, GRID, _fogging, records.store())
	var grid_moves: PackedInt32Array = res[1]
	if not grid_moves.is_empty():
		var gi := 0
		var gn := grid_moves.size()
		while gi + 2 < gn:
			var gm: Mover = _movers.get(grid_moves[gi])
			if gm != null:
				_move_in_grid(gm, Vector2i(grid_moves[gi + 1], grid_moves[gi + 2]))
			gi += 3
	var cr_placed: Variant = res[2]  # float64; float32 from an older library
	if not cr_placed.is_empty():
		var ci := 0
		var cn: int = cr_placed.size()
		while ci + 3 < cn:
			var unit := int(cr_placed[ci])
			var at := Vector3(cr_placed[ci + 1], cr_placed[ci + 2], cr_placed[ci + 3])
			creatures.placed(unit, at)
			if _mist_revision >= 0:
				var creature: Mover = _movers.get(unit)
				if creature != null:
					_set_record_hidden(creature, not fog.seen(Vector2(at.x, at.z)))
			ci += 4
	var fog_checks: Variant = res[3]
	if _fogging and not fog_checks.is_empty():
		var fi := 0
		var fn: int = fog_checks.size()
		while fi + 2 < fn:
			var fm: Mover = _movers.get(int(fog_checks[fi]))
			if fm != null and fm.slot >= 0:
				var hide: bool = not fog.seen(Vector2(fog_checks[fi + 1], fog_checks[fi + 2]))
				_set_record_hidden(fm, hide)
			fi += 3
	var fallback: PackedInt32Array = res[0]
	var i := 0
	var n := fallback.size()
	while i + 4 < n:
		_update(fallback[i], fallback[i + 1], fallback[i + 2], fallback[i + 3], fallback[i + 4])
		i += 5


## A binary frame's movers: whole records of WireDecode.MV_STRIDE numbers, read straight from the packed list.
func _handle_packed(list: Variant) -> void:
	var stride := WireDecode.MV_STRIDE
	var n: int = list.size() - stride + 1
	var i := 0
	while i < n:
		_update(list[i], list[i + 1], list[i + 2], list[i + 3], list[i + 4])
		i += stride
	_presize_pending()


## (presize) Room in the records store and the robot batches for every pending mover, once per burst.
func _presize_pending() -> void:
	if not presize or _pending.size() <= _presized:
		return
	var by_name := {}  # proto name -> count (the robots a swarm batch draws)
	for unit in _pending:
		var rec: Array = _pending[unit]
		var proto: ProtoDB.EntityProto = protos.entity(int(rec[0]))
		if proto != null and ROBOT_TYPES.has(proto.type) and RobotSwarm.handles(proto.name, proto.type):
			by_name[proto.name] = int(by_name.get(proto.name, 0)) + 1
	var t0 := Time.get_ticks_usec()
	records.reserve(_pending.size())
	for name in by_name:
		robots.reserve(str(name), int(by_name[name]))
	_presized = _pending.size()
	Probing.add("mv_presize", t0)


func _remove_unseen_mover(unit: int, m: Mover) -> void:
	creatures.remove(unit)
	_free(m)
	_count_type(m.type, -1)
	_movers.erase(unit)
	_node_movers.erase(unit)
	_lit.erase(unit)
	_waiting.erase(unit)
	vehicles.detach(unit)
	if m.robot and RobotItems.WORKER_TYPES.has(m.type):
		robot_items.mark_dirty()


func _end_frame() -> void:
	if _frame_tick < 0:
		return
	if _mv_nat != null:
		var gone_gpu: PackedInt32Array = _mv_nat.mv_end_frame(MISSING_FRAMES)
		for unit in gone_gpu:
			var mg: Mover = _movers.get(unit)
			if mg != null:
				_remove_unseen_mover(unit, mg)
		for unit in _node_movers.keys():
			var m: Mover = _node_movers.get(unit)
			if m == null or m.sim:
				continue
			if _seen.has(unit):
				m.missing = 0
			else:
				m.missing += 1
				if m.missing >= MISSING_FRAMES:
					_remove_unseen_mover(unit, m)
	else:
		for unit in _movers.keys():
			var m: Mover = _movers[unit]
			if m.sim:
				continue
			if _seen.has(unit):
				m.missing = 0
			else:
				m.missing += 1
				if m.missing >= MISSING_FRAMES:
					_remove_unseen_mover(unit, m)
	if not _pending.is_empty():
		for unit in _pending.keys():
			if _seen.has(unit):
				continue
			var rec: Array = _pending[unit]
			rec[5] = int(rec[5]) + 1
			if int(rec[5]) >= MISSING_FRAMES:
				_pending.erase(unit)
	_seen.clear()


## One mover's record: its unit, prototype and place (fixed), and its orientation x 1000
## (WireDecode.NO_ORIENTATION for a mover that has none). The prototype is looked up only for a new mover
## (or one whose prototype changed).
func _update(unit: int, proto_id: int, x: int, y: int, orient: int) -> void:
	if unit == puppet_unit:
		return
	_seen[unit] = true
	var m: Mover = _movers.get(unit)
	if m != null and m._nat != null:
		m._ticks = m.ticks
		m._spots = m.spots
		m._target = m.target
		m._from = m.from
		m._fixed = m.fixed
		m._last_orient = m.last_orient
		m._oriented = m.oriented
		m._to_tick = m.to_tick
		m._yaw_goal = m.yaw_goal
		m._key_gap = m.key_gap
		m._lag = m.lag
		m._walked = m.walked
		m._nat = null
	var tick := _frame_f if _frame_f >= 0.0 else float(_frame_tick)
	var stale_gap := _stale_gap if _frame_f >= 0.0 else maxf(60.0, clock.gap * 4.0)
	if m != null and m.proto_id == proto_id and m.to_tick >= 0.0 and x == m.fixed.x and y == m.fixed.y \
			and orient == m.last_orient and tick - m.to_tick <= stale_gap:
		if tick > m.to_tick:
			m.from = m.target
		m.to_tick = tick
		return
	if m != null:
		m.settled = false
	elif build_new_budget and not _building and dress_usec > 0 and _dressed_usec > dress_usec:
		# Kept as its record, made by _build_pending over the frames after (the frame's budget is spent).
		var pend: Array = _pending.get(unit, [])
		if pend.is_empty():
			_pending[unit] = [proto_id, x, y, orient, tick, 0]
			build_deferred += 1
		else:
			pend[0] = proto_id
			pend[1] = x
			pend[2] = y
			pend[3] = orient
			pend[4] = tick
			pend[5] = 0
		return
	if m == null or m.proto_id != proto_id:
		var proto: ProtoDB.EntityProto = protos.entity(proto_id)
		if proto == null:
			return
		if m == null:
			m = Mover.new()
			m.unit = unit
			m.node = Node3D.new()
			m.node.position = Vector3(x / 256.0, Visuals.flying_height(proto.type), y / 256.0)
			if proto.type == "locomotive":
				_add_headlights(m)
			else:
				var light_key := proto.name if VehicleLights.has(proto.name) else proto.type
				if VehicleLights.has(light_key) and not Helicopters.is_helper(proto.name):
					m.lights = VehicleLights.build(light_key)
					m.node.add_child(m.lights)
					_lit[unit] = m
			m.enemy = ENEMY_TYPES.has(proto.type)
			m.robot = ROBOT_TYPES.has(proto.type)
			_movers[unit] = m
			_node_movers[unit] = m
			m.proto_id = proto_id
			helicopters.met(unit, proto.name)
			planes.met(unit, proto, tick)
			if not _model_ready(proto):
				add_child(m.node)
				_waiting[unit] = true
			elif dress_new_budget and dress_usec > 0 and _dressed_usec > dress_usec:
				# Put off to _dress_some; its node joins the tree when it is dressed (an empty node drew nothing,
				# and a robot's or walking creature's leaves the tree again at once).
				_waiting[unit] = true
				_to_dress[unit] = true
				dress_deferred += 1
			else:
				m.on_rails = ROLLING_STOCK.has(proto.type)
				var td := Time.get_ticks_usec()
				add_child(m.node)
				_dress(unit, m, proto)
				_dressed_usec += Time.get_ticks_usec() - td
		if m.type != proto.type:
			_count_type(m.type, -1)
			_count_type(proto.type, 1)
		m.type = proto.type
		m.height = Visuals.flying_height(proto.type)
		m.on_rails = ROLLING_STOCK.has(proto.type)
	var pos := Vector3(x / 256.0, m.height, y / 256.0)
	# A train at full speed covers 1.4 tiles a tick, and simulated/legacy robots sleep up to 20 ticks:
	# grow the teleport threshold with ticks elapsed since the last actual position movement (`m.ticks[-1]`).
	var move_dt := tick - m.ticks[-1] if not m.ticks.is_empty() else tick - m.to_tick
	var teleport := maxf(TELEPORT, move_dt * TRAIN_SPEED)
	var fresh := m.to_tick < 0.0 or pos.distance_squared_to(m.target) > teleport * teleport or tick - m.to_tick > stale_gap
	var changed := fresh
	if fresh:
		# New, teleported, or not seen for a second: no gliding from where it was.
		m.ticks.clear()
		m.spots.clear()
		m.from = pos
		m.node.position = pos
	elif tick > m.to_tick:
		m.from = m.target
	if m.ticks.is_empty():
		m.ticks.append(tick)
		m.spots.append(pos)
	elif tick > m.ticks[-1] and pos != m.spots[-1]:
		var since := tick - m.ticks[-1]
		if since > maxf(m.key_gap * 3.0, STILL_TICKS):
			# It stood still: it set off about one step's time ago, not at the old position's tick.
			m.ticks.append(tick - m.key_gap)
			m.spots.append(m.spots[-1])
		else:
			m.key_gap = lerpf(m.key_gap, clampf(since, 1.0, STILL_TICKS), 0.5)
		var last_spot: Vector3 = m.spots[-1]
		var wdx := pos.x - last_spot.x
		var wdz := pos.z - last_spot.z
		m.walked += sqrt(wdx * wdx + wdz * wdz)
		m.ticks.append(tick)
		m.spots.append(pos)
		changed = true
		# Kept back as far as it is drawn behind (further while the mod is slowed down, `rate`):
		# drawn before its oldest position it would stand there.
		var keep := maxf(m.lag, clock.gap * GameClock.DELAY_SENDS) + m.key_gap * 2.0
		while m.ticks.size() > HISTORY_MAX or (m.ticks.size() > HISTORY and m.ticks[1] < tick - keep):
			m.ticks.remove_at(0)
			m.spots.remove_at(0)
	elif tick == m.ticks[-1] and pos != m.spots[-1]:
		m.spots[m.spots.size() - 1] = pos
		changed = true
	m.to_tick = tick
	m.target = pos
	m.proto_id = proto_id
	if x != m.fixed.x or y != m.fixed.y:
		m.fixed = Vector2i(x, y)
	m.last_orient = orient
	m.oriented = orient != WireDecode.NO_ORIENTATION
	var goal_was := m.yaw_goal
	if m.oriented:
		m.yaw_goal = Visuals.orientation_yaw(float(orient) / 1000.0)
		if fresh:
			m.node.rotation.y = m.yaw_goal  # appear facing its way, not turning into it (C1)
	else:
		var sx := m.target.x - m.from.x
		var sz := m.target.z - m.from.z
		if sx * sx + sz * sz > 0.0004:
			m.yaw_goal = atan2(-sx, -sz)
	if m.slot >= 0 and (changed or absf(m.yaw_goal - goal_was) > 0.0001):
		_write(m, fresh)
	if m.slot >= 0 and not m.sim:
		_sync_mv_track(m)


## Writes a GPU-drawn mover's record (mover_records.gd) from its history: its last four positions and
## their ticks, its lag (eased from where it is now towards what this update says, as
## _process_movers eases a node mover's), and what carries on from how it is drawn now (its facing,
## speed, flying, arms), so nothing jumps.
func _write(m: Mover, fresh: bool) -> void:
	var now := clock.tick
	if now < 0.0 or m.ticks.is_empty():
		return  # written once it has a position (a new mover is dressed before its first is kept)
	var want := maxf(clock.gap * GameClock.DELAY_SENDS, m.key_gap + clock.gap)
	var yaw0 := m.node.rotation.y
	var c0 := 0.0
	var c1 := 0.0
	var l0 := m.lag if m.lag >= 0.0 else want
	if m.recorded:
		yaw0 = records.yaw_at(m.slot, now)
		l0 = records.lag_at(m.slot, now)
		if m.bot != null:
			# Robots come every 20 ticks or so: their animation's state is worked out in full.
			var carry := records.robot_carry(m.slot)
			c0 = carry.x
			c1 = carry.y
	if fresh and m.oriented:
		yaw0 = m.yaw_goal
	m.recorded = true
	_sweep.set_recorded(m.unit, true)
	m.lag = l0
	var flags := m.rec_flags | (MoverRecords.HIDDEN if m.fogged else 0)
	# The lag eases as _process_movers eases a node mover's: towards two of the clock's gaps or a gap
	# and its own spacing, while the clock's gap eases to the one the messages say (`p`). The walked
	# distance is kept below a loop of the gait, where it repeats, so the number stays small.
	records.write(m.slot, m.spots, m.ticks, flags, m.height, m.walked, TAU / m.kind.y if m.kind.y > 0.0 else 0.0,
		now, l0, clock.gap, clock.gap_goal(), m.key_gap, clock.ease,
		yaw0, m.yaw_goal, c0, c1, m.kind.x, m.kind.y, m.kind.z, 1.5 if m.key_gap <= 4.0 else 1.0)
	if m.bot != null:
		_place_in_grid(m)
	elif m.creature:
		creatures.placed(m.unit, m.target)
	if _fogging or (_mist_revision >= 0 and m.creature):
		_fog_check(m)


## Where a mover is drawn now: its node, or for one the GPU draws, its record worked out here.
func _drawn_now(m: Mover) -> Vector3:
	if m.slot < 0 or not m.recorded:
		return m.node.position
	return records.position(m.slot)


func _sync_mv_track(m: Mover) -> void:
	if _mv_nat == null or m.slot < 0 or m.sim:
		return
	m._nat = null
	_mv_nat.mv_register(m.unit, m.proto_id, m._fixed.x, m._fixed.y, m._last_orient, m._oriented,
		m.slot, m.rec_flags, m.height, m.kind, m._to_tick, m._yaw_goal, m._key_gap, m._lag,
		m._walked, m.fogged, m.recorded, m.bot != null, m.creature, m._ticks, m._spots,
		m._target, m._from, m.cell.x, m.cell.y)
	m._nat = _mv_nat


func _move_in_grid(m: Mover, cell: Vector2i) -> void:
	if cell == m.cell:
		return
	_leave_grid(m)
	m.cell = cell
	_sweep.set_cell(m.unit, cell)
	var list: Dictionary = _robot_grid.get(cell, {})
	if list.is_empty():
		_robot_grid[cell] = list
	list[m] = true


func _place_in_grid(m: Mover) -> void:
	var t := m.target
	_move_in_grid(m, Vector2i(floori(t.x / GRID), floori(t.z / GRID)))


func _leave_grid(m: Mover) -> void:
	var old: Dictionary = _robot_grid.get(m.cell, {})
	old.erase(m)
	if old.is_empty():
		_robot_grid.erase(m.cell)
	m.cell = Vector2i(1 << 30, 0)
	_sweep.set_cell(m.unit, m.cell)


func _fog_check(m: Mover) -> void:
	var t := m.target
	var covered := _fogging or (_mist_revision >= 0 and m.creature)
	_set_record_hidden(m, covered and not fog.seen(Vector2(t.x, t.z)))


func _set_record_hidden(m: Mover, hide: bool) -> void:
	if hide != m.fogged:
		m.fogged = hide
		if m.creature:
			m.node.visible = not hide  # Posed (attacking) creatures do not read the GPU record.
		records.set_flag(m.slot, MoverRecords.HIDDEN, hide)
		if m._nat != null:
			m._nat.mv_set_fogged(m.unit, hide)
		if m.bot != null:
			m.bot.hidden = hide
		_sync_sim_charging(m)


## GPU-drawn movers and the remote view's fog: all of them when it comes or goes, else a slice a
## frame (its coverage changes about once a second), besides each one as its position arrives.
func _fog_records(fogging: bool) -> void:
	if fogging != _fogging:
		_fogging = fogging
		if fogging:  # (the sweep keeps simulated robots' positions to itself until the fog needs them)
			for m: Mover in _sim_movers.values():
				var swept: Variant = _sweep.target_of(m.unit)
				if swept is Vector3:
					m.target = swept
		for m: Mover in _movers.values():
			if m.slot >= 0:
				_fog_check(m)
		_fog_list.clear()
		_fog_at = 0
		return
	if not fogging:
		return
	if _fog_at >= _fog_list.size():
		_fog_list.clear()
		_fog_at = 0
		for unit in _movers:
			if (_movers[unit] as Mover).slot >= 0:
				_fog_list.append(unit)
	var end := mini(_fog_at + FOG_SLICE, _fog_list.size())
	for i in range(_fog_at, end):
		var m: Mover = _movers.get(_fog_list[i])
		if m != null and m.slot >= 0:
			_fog_check(m)
	_fog_at = end


## Where a mover is at tick `drawn`: between the two positions around it, or a little past the
## newest (up to half a send) when the next one is late. Coarse movers (robots) aren't run on past
## their newest position: they stop there, or the next one comes.
static func _drawn_at(m: Mover, drawn: float) -> Vector3:
	var n := m.ticks.size()
	if n < 2 or drawn <= m.ticks[0]:
		return m.spots[0] if n > 0 else m.target
	for i in range(1, n):
		if drawn <= m.ticks[i]:
			return m.spots[i - 1].lerp(m.spots[i], (drawn - m.ticks[i - 1]) / (m.ticks[i] - m.ticks[i - 1]))
	var span := m.ticks[n - 1] - m.ticks[n - 2]
	var f := minf((drawn - m.ticks[n - 2]) / span, 1.5 if m.key_gap <= 4.0 else 1.0)
	return m.spots[n - 2].lerp(m.spots[n - 1], f)


## Night from 0 to 1 (main.gd, with the sky): locomotives' headlights come on above 0.3.
## Runs every frame: it leaves settled movers settled (the skip path lifts the headlights itself, the energy is set
## here) and returns at once while the beam is unchanged (perf-fix-r1; before, it woke every mover every frame).
func set_night(n: float) -> void:
	var beam := Avatar.beam(n)
	if beam == _beam:
		return
	_beam = beam
	train_lights.set_beam(beam)
	if loco_light_pool:
		for unit in _loco_holders:
			var hm: Mover = _loco_holders[unit]
			for h: SpotLight3D in hm.headlights:
				h.light_energy = 7.0 * _beam
				h.visible = _beam > 0.01
		if _beam > 0.01 and _locos.size() > _loco_holders.size():
			_update_loco_lights()
		return
	var src: Dictionary = _node_movers if pick_node_movers else _movers
	for m in src.values():
		for h: SpotLight3D in m.headlights:
			h.light_energy = 7.0 * _beam
			h.visible = _beam > 0.01 and not _headlights_out(m.unit)


## Whether a locomotive's headlights are out (train_lights.gd). Never those of the one the character is in: its own
## light is out there.
func _headlights_out(unit: int) -> bool:
	return unit != driven and train_lights.dark(unit)


## Where a locomotive's headlights sit in its model: either side of its nose (models face north, -Z).
const HEADLIGHT_HEIGHT := 1.4
const HEADLIGHT_AHEAD := -3.2


func _new_headlight(side: float) -> SpotLight3D:
	var h := SpotLight3D.new()
	h.light_color = Color(1.0, 0.9, 0.9)
	h.spot_range = 30.0
	h.spot_angle = 18.0
	h.spot_attenuation = 0.5
	h.position = Vector3(side, HEADLIGHT_HEIGHT, HEADLIGHT_AHEAD)
	h.rotation.x = deg_to_rad(-6.0)
	h.light_energy = 7.0 * _beam
	h.visible = _beam > 0.01
	return h


func _acquire_loco_pair() -> Array:
	if not _loco_free_pool.is_empty():
		return _loco_free_pool.pop_back() as Array
	return [_new_headlight(-0.6), _new_headlight(0.6)]


func _attach_headlights(m: Mover, pair: Array) -> void:
	var sides := [-0.6, 0.6]
	for idx in 2:
		var h: SpotLight3D = pair[idx]
		h.position = Vector3(sides[idx], HEADLIGHT_HEIGHT, HEADLIGHT_AHEAD)
		h.rotation.x = deg_to_rad(-6.0)
		h.light_energy = 7.0 * _beam
		h.visible = _beam > 0.01
		m.node.add_child(h)
		m.headlights.append(h)
	_loco_holders[m.unit] = m


func _release_headlights(m: Mover) -> void:
	if m.headlights.is_empty():
		_loco_holders.erase(m.unit)
		return
	var pair: Array = []
	for h: SpotLight3D in m.headlights:
		if is_instance_valid(h):
			h.visible = false
			if is_instance_valid(m.node) and h.get_parent() == m.node:
				m.node.remove_child(h)
			pair.append(h)
	m.headlights.clear()
	_loco_holders.erase(m.unit)
	if pair.size() == 2:
		_loco_free_pool.append(pair)


func _loco_focus_xz() -> Vector2:
	if world != null and world.has_method("focus"):
		var wf: Variant = world.call("focus")
		if wf is Vector2:
			return wf as Vector2
	if creatures.target != null:
		return Vector2(creatures.target.position.x, creatures.target.position.z)
	if is_inside_tree() and get_viewport() != null:
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			return Vector2(cam.global_position.x, cam.global_position.z)
	return Vector2.ZERO


func _update_loco_lights() -> void:
	if not loco_light_pool:
		for unit in _locos:
			for h: SpotLight3D in (_locos[unit] as Mover).headlights:
				h.visible = _beam > 0.01 and not _headlights_out(unit)
		return
	if _beam <= 0.01 or _locos.is_empty():
		for unit in _loco_holders.keys():
			var hm: Mover = _loco_holders[unit]
			for h: SpotLight3D in hm.headlights:
				if is_instance_valid(h):
					h.visible = false
		return
	if _locos.size() <= LOCO_LIGHT_POOL_MAX:
		for unit in _locos:
			var lm: Mover = _locos[unit]
			var active := is_instance_valid(lm.node) and not lm.fogged and not _headlights_out(unit)
			if active and lm.headlights.is_empty() and _loco_holders.size() < LOCO_LIGHT_POOL_MAX:
				_attach_headlights(lm, _acquire_loco_pair())
				_lift_headlights(lm)
			elif not active and not lm.headlights.is_empty():
				_release_headlights(lm)
			elif active:
				for h: SpotLight3D in lm.headlights:
					h.light_energy = 7.0 * _beam
					h.visible = true
		return
	var fxz := _loco_focus_xz()
	_loco_cands.clear()
	for unit in _locos:
		var lm: Mover = _locos[unit]
		if not is_instance_valid(lm.node) or lm.fogged or _headlights_out(unit):
			continue
		var d2 := Vector2(lm.node.position.x, lm.node.position.z).distance_squared_to(fxz)
		_loco_cands.append([d2, lm])
	_loco_cands.sort_custom(_loco_cmp)
	var keep_n := mini(_loco_cands.size(), LOCO_LIGHT_POOL_MAX)
	var want := {}
	for i in keep_n:
		var lm: Mover = _loco_cands[i][1]
		want[lm.unit] = lm
	for unit in _loco_holders.keys():
		if not want.has(unit):
			_release_headlights(_loco_holders[unit] as Mover)
	for unit in want:
		var lm: Mover = want[unit]
		if lm.headlights.is_empty():
			_attach_headlights(lm, _acquire_loco_pair())
			_lift_headlights(lm)
		else:
			for h: SpotLight3D in lm.headlights:
				h.light_energy = 7.0 * _beam
				h.visible = true


func _add_headlights(m: Mover) -> void:
	_locos[m.unit] = m
	if loco_light_pool:
		if _loco_holders.size() < LOCO_LIGHT_POOL_MAX:
			_attach_headlights(m, _acquire_loco_pair())
		return
	for side in [-0.6, 0.6]:
		var h := _new_headlight(side)
		m.node.add_child(h)
		m.headlights.append(h)


## A locomotive's headlights over the add-on's hills under its nose (ground_height.gd): the model is
## lifted onto them in its shader, the lights are placed here, and at the flat height they sat inside
## raised ground. One height read a frame per locomotive, only while they shine.
func _lift_headlights(m: Mover) -> void:
	var nose := m.node.transform * Vector3(0.0, 0.0, HEADLIGHT_AHEAD)
	var y := HEADLIGHT_HEIGHT + GroundHeight.at(nose.x, nose.z)
	for h: SpotLight3D in m.headlights:
		h.position.y = y


## N1: the vehicle the character is in lights its cones at night, the others stay dark (the bridge
## doesn't say who drives them); over the hills under it (one height read a frame while lit).
## With the glare (vehicle_lights.gd, --headlight-glare=off: only ours), one that moved in the last
## HOLD_S seconds lights too: something drives it.
func _light_vehicles() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var others := 0
	for unit in _lit:
		var m: Mover = _lit[unit]
		if not is_instance_valid(m.node):
			continue
		var on: bool = unit == driven
		if VehicleLights.glare_enabled:
			var p := m.node.position
			if m.light_seen == Vector3.INF:
				m.light_seen = p
			elif Vector2(p.x - m.light_seen.x, p.z - m.light_seen.z).length_squared() > 0.0025:
				m.light_seen = p
				m.light_moved = now
			if not on and now - m.light_moved < VehicleLights.HOLD_S and others < VehicleLights.MAX_OTHERS:
				on = true
				others += 1
		var beam := _beam if on else 0.0
		var ground := 0.0
		if beam > 0.01:
			ground = GroundHeight.at(m.node.position.x, m.node.position.z) - m.node.position.y
		VehicleLights.apply(m.lights, beam, ground)
		var glow := clampf(beam, 0.0, 1.0) if VehicleAnim.enhanced else 0.0
		for hm in m.headlight_meshes:
			if is_instance_valid(hm):
				hm.set_instance_shader_parameter("f3d_glow", glow)


## Drops a mover at once (it died) instead of waiting for it to stop showing up.
## `died` false: it only goes, with no body left lying.
func remove(unit: int, died := true) -> void:
	var m: Mover = _movers.get(unit)
	if m != null:
		if died and m.type == "spider-unit" and creatures != null:
			var proto_name := proto_name_of(unit)
			var pos := _drawn_now(m)
			var yw := yaw_of(unit)
			var vel: Vector3 = vehicles.velocity_of(unit) if vehicles != null else Vector3.ZERO
			var parts: Array = vehicles.part_transforms(unit) if vehicles != null else []
			creatures.died_spider(unit, proto_name, pos, yw, vel, parts)
		creatures.remove(unit, died)  # first: a GPU-drawn one falls where its record has it
		_free(m)
		_count_type(m.type, -1)
		_movers.erase(unit)
		_sim_movers.erase(unit)
		_sweep.erase(unit)
		_follow_movers.erase(unit)
		_node_movers.erase(unit)
		_waiting.erase(unit)
		_lit.erase(unit)
		vehicles.detach(unit)
		if m.robot and RobotItems.WORKER_TYPES.has(m.type):
			robot_items.mark_dirty()
	_pending.erase(unit)


## Where a mover is drawn, or null.
func position_of(unit: int) -> Variant:
	var m: Mover = _movers.get(unit)
	if m == null:
		return null
	return _drawn_now(m)


## Where each of `units` is drawn, for the native packers (combat.gd's bars, stickers.gd): the slot of its record, or -1
## with its place written into `at` (the same length), or -2 for one that isn't here or is under the fog.
func drawn_slots(units: PackedInt64Array, at: PackedVector3Array) -> PackedInt32Array:
	var slots := PackedInt32Array()
	slots.resize(units.size())
	for i in units.size():
		var m: Mover = _movers.get(units[i])
		if m == null or m.fogged:
			slots[i] = -2
		elif m.slot >= 0 and m.recorded:
			slots[i] = m.slot
		else:
			slots[i] = -1
			at[i] = m.node.position
	return slots


## Top of a mover's model above its origin (tiles), or -1 when unknown.
func top_of(unit: int) -> float:
	var m: Mover = _movers.get(unit)
	if m == null:
		return -1.0
	var proto: ProtoDB.EntityProto = protos.entity(m.proto_id) if protos != null else null
	if proto == null:
		return -1.0
	var top := ModelLibrary.top_for(proto.name)
	if top > 0.0:
		return top
	return Visuals.height_for(proto)


## The prototype id of a mover, 0 when it isn't here.
func proto_of(unit: int) -> int:
	var m: Mover = _movers.get(unit)
	return m.proto_id if m != null else 0


## How many GPU-drawn robots are in the grid cells within `radius` of `from`, and where one of them, any, is:
## [how many, its place, its prototype id]. For their chirps (event_sounds.gd).
func robot_sample(from: Vector3, radius: float) -> Array:
	var n := 0
	var pick: Mover = null
	for cx in range(floori((from.x - radius) / GRID), floori((from.x + radius) / GRID) + 1):
		for cz in range(floori((from.z - radius) / GRID), floori((from.z + radius) / GRID) + 1):
			var here: Dictionary = _robot_grid.get(Vector2i(cx, cz), {})
			if here.is_empty():
				continue
			n += here.size()
			if randi() % n < here.size():
				pick = here.keys()[randi() % here.size()]
	var at: Variant = position_of(pick.unit) if pick != null else null
	return [n, at, pick.proto_id] if at is Vector3 else [0, Vector3.ZERO, 0]


## The prototype id of the mover of one of `types` whose latest sent position is nearest `at` (in
## 1/256 tile) within half a tile, or 0: what the bridge's `me` `rx`/`ry` name when it is a vehicle.
func proto_near(at: Vector2i, types: Array) -> int:
	var best := 0
	var best_d := 128 * 128 + 1
	for unit in _movers:
		var m: Mover = _movers[unit]
		if not types.has(m.type):
			continue
		var d := (m.fixed - at).length_squared()
		if d < best_d:
			best_d = d
			best = m.proto_id
	return best


## Which way a mover faces as drawn now (radians about up), or 0 for none.
func yaw_of(unit: int) -> float:
	var m: Mover = _movers.get(unit)
	if m == null:
		return 0.0
	if m.slot < 0 or not m.recorded:
		return m.node.rotation.y
	return records.state(m.slot)["yaw"]


## [[unit, node], ...] of the movers of one prototype type (rockets.gd lifts cargo pods and hides
## a launching rocket).
## A mover's node and prototype name (turrets.gd turns vehicles' turrets), or null / "".
func node_of(unit: int) -> Node3D:
	var m: Mover = _movers.get(unit)
	return m.node if m != null else null


## Its prototype's id, or 0 (alt_overlay.gd: a locomotive's fuel icons, K1).
func proto_id_of(unit: int) -> int:
	var m: Mover = _movers.get(unit)
	return m.proto_id if m != null else 0


func proto_name_of(unit: int) -> String:
	var m: Mover = _movers.get(unit)
	if m == null:
		return ""
	var proto: ProtoDB.EntityProto = protos.entity(m.proto_id)
	return proto.name if proto != null else ""


## Whether the remote view's fog is hiding this mover.
func is_fogged(unit: int) -> bool:
	var m: Mover = _movers.get(unit)
	return m != null and m.fogged


func _has_gpu_type(types: Array) -> bool:
	if _gpu_type_counts.is_empty():
		return false
	for t in types:
		if int(_gpu_type_counts.get(str(t), 0)) > 0:
			return true
	return false


func units_of_type(type: String) -> Array:
	var out: Array = []
	if int(_type_counts.get(type, 0)) <= 0:
		return out
	var src: Dictionary = _node_movers if (pick_node_movers and int(_gpu_type_counts.get(type, 0)) == 0) else _movers
	for unit in src:
		var m: Mover = src[unit]
		if m.type == type:
			out.append([unit, m.node])
	return out


func _count_type(type: String, by: int) -> void:
	if type == "":
		return
	var n := int(_type_counts.get(type, 0)) + by
	if n > 0:
		_type_counts[type] = n
	else:
		_type_counts.erase(type)


func _count_gpu_type(type: String, by: int) -> void:
	if type == "":
		return
	var n := int(_gpu_type_counts.get(type, 0)) + by
	if n > 0:
		_gpu_type_counts[type] = n
	else:
		_gpu_type_counts.erase(type)


## True when a flying robot is drawn within `radius` tiles of `from` (on the ground plane).
func robot_near(from: Vector3, radius: float) -> bool:
	for m: Mover in _near(from, radius):
		if m.robot and _within(m, from, radius):
			return true
	return false


## The fluid wagons, for wagon_arms.gd: [[unit, where it stands or goes (tiles), the way it faces, how high its rails
## are], ...].
func fluid_wagons() -> Array:
	var out: Array = []
	if int(_type_counts.get("fluid-wagon", 0)) == 0:
		return out
	var src: Dictionary = _node_movers if (pick_node_movers and int(_gpu_type_counts.get("fluid-wagon", 0)) == 0) else _movers
	for unit in src:
		var m: Mover = src[unit]
		if m.type == "fluid-wagon":
			var at := m.target
			out.append([int(unit), Vector2(at.x, at.z), Vector2(-sin(m.yaw_goal), -cos(m.yaw_goal)), m.rail_h])
	return out


## What a robot drawn within `radius` of a building at `at` does there (anim.gd's doors): `charging` true: one
## stands there charging; else one lands, starts, takes or brings something: within `own` tiles of the building's
## middle it last stood and is on its first leg from there, or the leg it is on ends. One waiting to charge or passing
## over does neither, the port it once left among them. A robot of the older messages (`mv`: no legs, only places)
## counts whatever it does, as robot_near. What it does is asked before where it is drawn: at a busy port few pass.
func robot_at_work(at: Vector3, radius: float, own: float, charging: bool) -> bool:
	var here := Vector2(at.x, at.z)
	for m: Mover in _near(at, radius):
		if m.robot and (not m.sim or _robot_for(m, here, own, charging)) and _within(m, at, radius):
			return true
	return false


## robot_at_work's question of one simulated robot, but for where it is.
func _robot_for(m: Mover, here: Vector2, own: float, charging: bool) -> bool:
	var charges: bool = m.sim_flags & RB_CHARGING != 0
	if charging:
		return charges and m.sim_state == RB_HOVER
	if charges or m.sim_state == RB_ORBIT or m.sim_state == RB_FOLLOW:
		return false
	var own2 := own * own
	if m.sim_state != RB_HOVER and m.sim_flags & RB_HAS_NEXT != 0 and clock.tick >= m.sim_t_arr1:
		return m.sim_end2.distance_squared_to(here) <= own2 or m.sim_end1.distance_squared_to(here) <= own2  # its second leg
	return m.sim_home.distance_squared_to(here) <= own2 \
			or (m.sim_state != RB_FLY_DIR and m.sim_end1.distance_squared_to(here) <= own2)


## Whether a mover is drawn within `radius` (on the ground plane) of `from`. A GPU-drawn one is first
## ruled out by its newest position (it is drawn within DRAWN_SLACK of it), its record worked out
## only when it may be.
func _within(m: Mover, from: Vector3, radius: float) -> bool:
	var at := m.node.position
	if m.slot >= 0 and m.recorded:
		if not m.sim and Vector2(m.target.x - from.x, m.target.z - from.z).length() > radius + DRAWN_SLACK:
			return false
		at = records.position(m.slot)
	return Vector2(at.x - from.x, at.z - from.z).length() <= radius


## The non-enemy movers in the grid cells within `radius` (on the ground plane) of `from`: every
## roboport and gate asks, and looking through a thousand robots for each was most of anim.gd's time.
## GPU-drawn robots are kept in their cells as their positions arrive (_robot_grid), the few moved
## here put in theirs at most once a frame.
func _near(from: Vector3, radius: float) -> Array:
	var out: Array = []
	var r := radius + DRAWN_SLACK
	for cx in range(floori((from.x - r) / GRID), floori((from.x + r) / GRID) + 1):
		for cz in range(floori((from.z - r) / GRID), floori((from.z + r) / GRID) + 1):
			var robots_here: Dictionary = _robot_grid.get(Vector2i(cx, cz), {})
			if not robots_here.is_empty():
				out.append_array(robots_here.keys())
	if _grid_frame != _frame:
		_grid_frame = _frame
		_grid.clear()
		for m: Mover in _node_movers.values():
			if not m.enemy:
				var cell := Vector2i(floori(m.node.position.x / GRID), floori(m.node.position.z / GRID))
				var list: Array = _grid.get(cell, [])
				if list.is_empty():
					_grid[cell] = list
				list.append(m)
	for cx in range(floori((from.x - radius) / GRID), floori((from.x + radius) / GRID) + 1):
		for cz in range(floori((from.z - radius) / GRID), floori((from.z + radius) / GRID) + 1):
			var list: Array = _grid.get(Vector2i(cx, cz), [])
			if not list.is_empty():
				out.append_array(list)
	return out

## The mover of one of these types nearest a ground point, within `radius` tiles:
## [unit, proto id, fixed position], or [] (player_input.gd opens vehicles and wagons this way).
func pick(point: Vector2, radius: float, types: Array) -> Array:
	var best: Array = []
	var best_distance := radius
	var src: Dictionary = _node_movers if (pick_node_movers and not _has_gpu_type(types)) else _movers
	for unit in src:
		var m: Mover = src[unit]
		if not types.has(m.type):
			continue
		var d := Vector2(m.node.position.x, m.node.position.z).distance_to(point)
		if d <= best_distance:
			best_distance = d
			best = [unit, m.proto_id, m.fixed]
	return best


## The rolling stock on the ground's rails whose centre is within `radius` of `at`: [centres
## (PackedVector2Array), yaws (PackedFloat32Array)] (stock_couple.gd).
func stock_near(at: Vector2, radius: float) -> Array:
	var centres := PackedVector2Array()
	var yaws := PackedFloat32Array()
	for unit in _node_movers:
		var m: Mover = _node_movers[unit]
		if not m.on_rails or m.rail_h > 0.5:
			continue
		var p := Vector2(m.node.position.x, m.node.position.z)
		if p.distance_squared_to(at) <= radius * radius:
			centres.append(p)
			yaws.append(m.node.rotation.y)
	return [centres, yaws]


## The mover of one of these types that the mouse ray (`from`, `dir`, world space) hits first:
## [unit, proto id, fixed position, centre (Vector2 tiles), half size (Vector2), yaw, distance along
## the ray, world hover Y lift above terrain], or [].
## Each mover is hit within its selection box turned by its orientation, as tall as its model
## (and anywhere on the model, where that sticks out of the box), so a click anywhere on a train,
## car, tank or spidertron opens it, not the rail or ground behind it.
func pick_ray(from: Vector3, dir: Vector3, types: Array) -> Array:
	if dir.length_squared() < 1e-12:
		return []
	var ray_dir := dir.normalized()
	var best: Array = []
	var best_distance := INF
	var wanted := {}
	for t in types:
		wanted[t] = true
	var src: Dictionary = _node_movers if (pick_node_movers and not _has_gpu_type(types)) else _movers
	for unit in src:
		var m: Mover = src[unit]
		if m.fogged or not wanted.has(m.type):
			continue
		var proto: ProtoDB.EntityProto = protos.entity(m.proto_id)
		if proto == null:
			continue
		if not is_instance_valid(m.node) or not m.node.is_inside_tree():
			continue  # dressing put off (--movers-dress-new): global_transform would be identity
		# All mover shaders lift by GroundHeight while m.node.position.y holds rail_h / flight height
		# (rolling stock and spidertrons have empty lift_meshes because they lift per-vertex, not rigid).
		var lift := GroundHeight.at(m.node.position.x, m.node.position.z)
		var ray_from := from - Vector3(0.0, lift, 0.0)
		var box: AABB
		if pick_sphere:
			var kids := m.node.get_child_count()
			if m.pick_r < 0.0 or kids != m.pick_kids or _frame - m.pick_frame >= PICK_SPHERE_FRAMES or _frame < m.pick_frame:
				box = pick_box(m.node, proto)
				m.pick_c = box.get_center()
				m.pick_r = box.size.length() * 0.5 * PICK_SPHERE_GROW + 0.25
				m.pick_kids = kids
				m.pick_frame = _frame
			var gt := m.node.global_transform
			var to_c := gt * m.pick_c - ray_from
			var r := m.pick_r * maxf(gt.basis.get_scale().x, maxf(gt.basis.get_scale().y, gt.basis.get_scale().z))
			if to_c.length_squared() > r * r:
				var along := to_c.dot(ray_dir)
				if along < 0.0 or (to_c - ray_dir * along).length_squared() > r * r:
					continue
			if box.size == Vector3.ZERO:
				box = pick_box(m.node, proto)
		else:
			box = pick_box(m.node, proto)
		pick_box_tests += 1
		var inv := m.node.global_transform.affine_inverse()
		var local_from := inv * ray_from
		var local_dir := inv.basis * ray_dir
		var d := INF
		if box.has_point(local_from):
			# Never block 1st-person view with the vehicle we are driving, or a mover behind the gaze;
			# allow close-up 1st-person picks when looking into the mover's box toward its centre.
			if unit == driven:
				continue
			var to_center := box.get_center() - local_from
			var along := to_center.dot(local_dir)
			if along <= 0.0:
				continue
			d = maxf(0.0, along / maxf(local_dir.length_squared(), 1e-6))
		else:
			var hit = box.intersects_ray(local_from, local_dir)
			if hit == null:
				continue
			d = (m.node.global_transform * (hit as Vector3)).distance_to(ray_from)
		if d < best_distance:
			best_distance = d
			var c := proto.center()
			var at := m.node.global_transform * Vector3(c.x, 0.0, c.y)
			best = [unit, m.proto_id, m.fixed, Vector2(at.x, at.z), proto.size() * 0.5, m.node.rotation.y, d, at.y]
	return best


## World hover Y lift above terrain for a `pick_ray` result (e.g. elevated train rail height, 0 on ground).
static func hover_y(pick_result: Array) -> float:
	return float(pick_result[7]) if pick_result.size() > 7 else 0.0


## A mover's box for picking, in its node's space: the selection box (x east, z south when facing
## north), as tall as the model, grown to take in the model where it sticks out.
static func pick_box(node: Node3D, proto: ProtoDB.EntityProto) -> AABB:
	var box := AABB(Vector3(proto.box_min.x, 0.0, proto.box_min.y), Vector3(proto.size().x, Visuals.height_for(proto), proto.size().y))
	for child in node.get_children():
		var mesh := _mesh_of(child)
		if mesh != null:
			box = box.merge((child as Node3D).transform * mesh.get_aabb())
	return box


## Where the nearest enemy within `max_range` of `from` is drawn, or null.
func nearest_enemy(from: Vector3, max_range: float) -> Variant:
	var found := nearest_enemy_unit(from, max_range)
	return null if found.is_empty() else found[1]


## The enemy nearest `from` within `max_range`: [its unit number, where it is drawn now], or [].
func nearest_enemy_unit(from: Vector3, max_range: float) -> Array:
	var best: Array = []
	var best_distance := max_range
	for m: Mover in _movers.values():
		if m.enemy:
			if m.slot >= 0 and m.recorded and m.target.distance_to(from) > best_distance + DRAWN_SLACK:
				continue
			var at := _drawn_now(m)
			var d := at.distance_to(from)
			if d <= best_distance:
				best_distance = d
				best = [m.unit, at]
	return best


## Where the non-enemy mover (a vehicle, a train, a robot) nearest `from` on the ground plane is
## drawn now, within `radius`, or null (acid lands on the car its spitter attacks, weapon_fx.gd).
func friendly_nearest(from: Vector3, radius: float) -> Variant:
	var best = null
	var best_distance := radius
	for m: Mover in _near(from, radius):
		# Flying robots aren't what acid lands on: one passing over a wall drew the wall's acid under it.
		if m.robot or not _within(m, from, radius):
			continue
		var at := _drawn_now(m)
		var d := Vector2(at.x - from.x, at.z - from.z).length()
		if d <= best_distance:
			best_distance = d
			best = at
	return best


## True when a mover of the player's side (a vehicle, a train, another player's character, and a
## flying robot only when `robots`) is within `max_range` of `from`: gates open for them (anim.gd).
func friendly_near(from: Vector3, max_range: float, robots := true) -> bool:
	for m: Mover in _near(from, max_range):
		if (robots or not m.robot) and _within(m, from, max_range):
			return true
	return false


## As friendly_near, but each mover's reach grows with its speed: max(`max_range`, `lead` seconds of its
## travel at the speed its last two positions show), so a fast vehicle opens a gate before it arrives (anim.gd).
## Speeds are capped at LEAD_SPEED_CAP tiles a second (a teleport isn't a speed).
const LEAD_SPEED_CAP := 60.0
func friendly_near_moving(from: Vector3, max_range: float, lead: float, robots := true) -> bool:
	var outer := maxf(max_range, lead * LEAD_SPEED_CAP)
	for m: Mover in _near(from, outer):
		if robots or not m.robot:
			if _within(m, from, maxf(max_range, lead * speed_of(m))):
				return true
	return false


## A mover's speed in tiles a second from its last two positions as sent (0 with fewer, or standing).
static func speed_of(m: Mover) -> float:
	if m._nat != null:
		return float(m._nat.mv_speed_of(m.unit))
	var n := m.spots.size()
	if n < 2 or m.ticks.size() < 2:
		return 0.0
	var dt := m.ticks[n - 1] - m.ticks[n - 2]
	if dt <= 0.0:
		return 0.0
	return minf(LEAD_SPEED_CAP, Vector2(m.spots[n - 1].x - m.spots[n - 2].x, m.spots[n - 1].z - m.spots[n - 2].z).length() * 60.0 / dt)


func _process(delta: float) -> void:
	var started := Time.get_ticks_usec()
	_process_movers(delta)
	process_usec = Time.get_ticks_usec() - started


## --movers-dress-usec=N and --movers-sim-usec=N (0: no limit), read once.
static func _read_args() -> void:
	if _dress_arg_read:
		return
	_dress_arg_read = true
	for a in Switches.args():
		if a.begins_with("--movers-dress-usec="):
			dress_usec = maxi(0, int(a.substr(20)))
		elif a.begins_with("--movers-sim-usec="):
			sim_usec = maxi(0, int(a.substr(18)))


func _process_movers(delta: float) -> void:
	_frame += 1
	_dressed_usec = 0
	_read_args()
	if _model_generation != ModelLibrary.generation:
		_model_generation = ModelLibrary.generation
		_refresh_due = true
		_unsettle_all()
		var t0 := Time.get_ticks_usec()
		for unit in _waiting.keys():
			var m: Mover = _movers.get(unit)
			var proto: ProtoDB.EntityProto = protos.entity(m.proto_id) if m != null else null
			if proto == null:
				_waiting.erase(unit)
				_to_dress.erase(unit)
			elif _model_ready(proto):
				_to_dress[unit] = true
		Probing.add("mv_ready", t0)
	if _refresh_due:
		var t0 := Time.get_ticks_usec()
		_refresh_due = not robots.refresh(dress_usec)
		Probing.add("mv_refresh", t0)
	if not _sim_queue.is_empty():
		_drain_sim()
	if not _pending.is_empty():
		_build_pending()
	if not _to_dress.is_empty():
		_dress_some()
	if train_lights.due:
		train_lights.place(_movers)
	var t0_move := Time.get_ticks_usec()
	var t := 1.0 - exp(-delta * FOLLOW_RATE)
	var drawn := clock.advance(delta)
	records.frame(clock.tick, clock.rate, 0.0 if MomentHold.on else delta)
	Probing.add("mvx_records", t0_move)
	var tq := Time.get_ticks_usec()
	var fogging: bool = fog != null and fog.hiding()
	var revision := int(fog.exploration_revision) if fog != null and fog.has_method("exploring") and fog.exploring() else -1
	var mist_changed := revision != _mist_revision
	_mist_revision = revision
	if mist_changed and fogging == _fogging:
		for unit in creatures._creatures:
			var creature: Mover = _movers.get(unit)
			if creature != null and creature.slot >= 0:
				_fog_check(creature)
	_fog_records(fogging)
	Probing.add("mvx_fog", tq)
	tq = Time.get_ticks_usec()
	_sim_grid_sweep()
	Probing.add("mvx_sweep", tq)
	tq = Time.get_ticks_usec()
	if not _follow_movers.is_empty():
		_update_follow_movers()
	if not _docking.is_empty():
		_step_docking(delta)
	var behind := clock.gap * GameClock.DELAY_SENDS
	var now := clock.tick
	var focus := Vector2.INF
	if creatures.target != null:
		focus = Vector2(creatures.target.position.x, creatures.target.position.z)
	still_skipped = 0
	# M2: rolling stock waiting for its rails' heights (one native call after the loop).
	var rail_batch := world != null and _rail_native_ready()
	var rail_ms: Array[Mover] = []
	var rail_was := PackedVector3Array()
	var rail_yaw := PackedFloat64Array()
	var rail_pts := PackedVector2Array()
	var rail_h := PackedFloat64Array()
	for m: Mover in _node_movers.values():
		if m.sim:
			if fogging or m.fogged:
				var hide: bool = fogging and not fog.seen(Vector2(m.target.x, m.target.z))
				if hide != m.fogged:
					m.fogged = hide
					m.node.visible = not hide
					if m.shadow != null:
						m.shadow.visible = not hide
			var eval_t := now if now >= 0.0 else m.sim_t0
			var sim_step := _eval_sim_node(m, eval_t, clock.rate, delta, t)
			m.node.position = sim_step[0]
			m.node.rotation.y = sim_step[1]
			if m.card != null:
				_update_card(m, null, float(sim_step[2]) > 0.001)
			if m.shadow != null:
				m.shadow.position = Vector3(m.node.position.x, 0.03, m.node.position.z) + SHADOW_OFFSET
				m.shadow.rotation.y = m.node.rotation.y
			if m.sim_charging and not m.fogged and robots.charge_sparks_enabled and vehicles != null and vehicles.sprites != null:
				m.charge_fx -= delta
				if m.charge_fx <= 0.0:
					m.charge_fx = RobotSwarm.CHARGE_SPARK_EVERY * randf_range(0.7, 1.3)
					RobotSwarm.emit_charge_sparks(vehicles.sprites, m.node.position)
			continue
		var check_visibility := fogging or (_mist_revision >= 0 and m.enemy)
		if check_visibility or m.fogged:
			var hide: bool = check_visibility and not fog.seen(Vector2(m.target.x, m.target.z))
			if hide != m.fogged:
				m.fogged = hide
				m.node.visible = not hide
				if m.shadow != null:
					m.shadow.visible = not hide
		if m.creature and focus != Vector2.INF and not m.fogged:
			var away := focus.distance_squared_to(Vector2(m.node.position.x, m.node.position.z))
			if away > CREATURE_FAR * CREATURE_FAR:
				if (_frame + m.stagger) % 3 != 0:
					continue
			elif away > CREATURE_NEAR * CREATURE_NEAR and (_frame + m.stagger) % 2 != 0:
				continue
		# Drawn a step behind its own updates too, so a robot's next position is nearly always in.
		# Eased like the clock's gap: when updates come further apart (the mod's `rate`) the mover
		# learns its new spacing in a few updates, and jumping back that far would step it backwards.
		var want := maxf(behind, m.key_gap + clock.gap)
		if m.lag < 0.0:
			m.lag = want
		else:
			m.lag = move_toward(m.lag, want, delta * clock.rate * (0.5 if want > m.lag else 1.0))
		var lag := m.lag
		if m.settled:
			# Still drawn past its last step (the clock may step back): nothing of it would change.
			if drawn >= 0.0 and now - lag >= m.still_from:
				still_skipped += 1
				if _beam > 0.01 and not m.headlights.is_empty():
					_lift_headlights(m)
				continue
			m.settled = false
		var was: Vector3 = m.node.position
		var yaw_was: float = m.node.rotation.y
		m.node.position = _drawn_at(m, now - lag) if drawn >= 0.0 else m.node.position
		m.node.rotation.y = lerp_angle(m.node.rotation.y, m.yaw_goal, t)
		if m.on_rails and rail_batch:
			var at := Vector2(m.node.position.x, m.node.position.z)
			var fwd := _bogie_offset(m.node.rotation.y)
			rail_ms.append(m)
			rail_was.append(was)
			rail_yaw.append(yaw_was)
			rail_pts.append(at + fwd)
			rail_pts.append(at - fwd)
			rail_h.append(m.rail_h)
			rail_h.append(m.rail_h)
			continue
		var rails_still := true
		if m.on_rails and world != null:
			rails_still = _ride_rails(m, delta, t)
		_finish_move(m, was, yaw_was, rails_still, drawn, now, delta)
	if not rail_ms.is_empty():
		var heights := _rail_heights_native(rail_pts, rail_h)
		for i in rail_ms.size():
			var m := rail_ms[i]
			var rails_still := _ride_rails_at(m, heights[i * 2], heights[i * 2 + 1], delta, t)
			_finish_move(m, rail_was[i], rail_yaw[i], rails_still, drawn, now, delta)
	if drawn >= 0.0 and not helicopters.is_empty():
		helicopters.step(self, now, delta)
	if planes.due(eprops):
		planes.read(eprops)
		for m: Mover in _node_movers.values():
			var proto: ProtoDB.EntityProto = protos.entity(m.proto_id)
			if proto != null:
				planes.met(m.unit, proto, m.to_tick)
	if drawn >= 0.0 and not planes.is_empty():
		planes.step(self, now, delta)
	if not _doors_moving.is_empty():
		_move_doors(0.0 if MomentHold.on else delta)
	if avatar != null:
		avatar.ride_lift = helicopters.offset_of(driven) + planes.ride_lift(driven, self)
	Probing.add("mvx_loop", tq)
	tq = Time.get_ticks_usec()
	_light_vehicles()
	_update_loco_lights()
	Probing.add("mvx_lights", tq)
	Probing.add("mv_move", t0_move)
	var t0_draw := Time.get_ticks_usec()
	robots.draw(delta)
	Probing.add("mv_robots", t0_draw)
	var t0_ri := Time.get_ticks_usec()
	robot_items.draw(delta, _movers)
	Probing.add("mv_robot_items", t0_ri)


## How far from a wagon's centre its bogies are (tiles; Factorio's wagons are 6 long, joined 4 apart).
const BOGIE := 2.0


## The rest of a node mover's frame once its position, yaw and rails' height are in: lights, card, wheels,
## shadow, lift, and whether it settled (M1).
func _finish_move(m: Mover, was: Vector3, yaw_was: float, rails_still: bool, drawn: float, now: float, delta: float) -> void:
	if _beam > 0.01 and not m.headlights.is_empty():
		_lift_headlights(m)
	if m.on_rails and _beam > 0.01 and GroundHeight.is_on():
		train_lights.lift(m)
	if m.card != null:
		_update_card(m, null, m.node.position.distance_squared_to(was) > CARD_STILL * CARD_STILL)
	if not m.wheels.is_empty():
		_roll_wheels(m, m.node.position - was, wrapf(m.node.rotation.y - yaw_was, -PI, PI), delta)
	if m.shadow != null:
		m.shadow.position = Vector3(m.node.position.x, 0.03, m.node.position.z) + SHADOW_OFFSET
		m.shadow.rotation.y = m.node.rotation.y
	if not m.lift_meshes.is_empty():
		_lift_at(m)
	if skip_still and rails_still and drawn >= 0.0 and m.card == null and not m.creature \
			and Engine.get_process_frames() >= m.rails_until \
			and m.node.position == was and absf(angle_difference(m.node.rotation.y, m.yaw_goal)) < SETTLE_ANGLE \
			and absf(m.steer) < SETTLE_ANGLE:
		var from := _still_from(m)
		if now - m.lag >= from:
			m.settled = true
			m.still_from = from


## Rolling stock at the rails' height under it (world.gd rail_height): the height under its front and
## back bogies, so up a ramp it climbs and pitches with the slope as Factorio's do. A jump between the
## levels (spawned on a bridge, a level decided anew) eases in at 20 tiles a second; on the rails it
## follows them exactly (easing at 6 a second, as before, left fast trains under a ramp's top).
## --elevated-trains=old: the height under its centre, eased, no pitch.
func _ride_rails(m: Mover, delta: float, t: float) -> bool:
	var at := Vector2(m.node.position.x, m.node.position.z)
	if ModelLibrary.elevated_old:
		var goal_old: float = world.rail_height(at, m.rail_h)
		m.rail_h = move_toward(m.rail_h, goal_old, delta * 6.0)
		m.node.position.y = m.rail_h
		return m.rail_h == goal_old
	var fwd := _bogie_offset(m.node.rotation.y)
	var front: float = world.rail_height(at + fwd, m.rail_h)
	var back: float = world.rail_height(at - fwd, m.rail_h)
	return _ride_rails_at(m, front, back, delta, t)


## From its front and back bogie's rails' height (_ride_rails, or MoversNative.rail_heights for a batch).
func _ride_rails_at(m: Mover, front: float, back: float, delta: float, t: float) -> bool:
	var goal := (front + back) * 0.5
	m.rail_h = goal if absf(goal - m.rail_h) <= 1.0 else move_toward(m.rail_h, goal, delta * 20.0)
	m.node.position.y = m.rail_h
	var pitch := atan2(front - back, 2.0 * BOGIE) if absf(goal - m.rail_h) < 0.01 else 0.0
	m.node.rotation.x = lerp_angle(m.node.rotation.x, pitch, t)
	# Settled (M1) once on the rails' height and at its pitch.
	return m.rail_h == goal and absf(angle_difference(m.node.rotation.x, pitch)) < SETTLE_ANGLE


static func _bogie_offset(yaw: float) -> Vector2:
	return Vector2(-sin(yaw), -cos(yaw)) * BOGIE


## M2: this layer's MoversNative with rail_heights, or null (--elevated-trains=old,
## the class or method missing, or a world without world.gd's _rail_grid, as the tests' stub worlds).
func _rail_native_ready() -> bool:
	if ModelLibrary.elevated_old or not world.has_method("_rail_grid"):
		return false
	if not _rail_nat_tried:
		_rail_nat_tried = true
		if MoverRecords.NativeLibrary.ensure() and ClassDB.class_exists(&"MoversNative"):
			var nat: RefCounted = ClassDB.instantiate(&"MoversNative")
			if nat != null and nat.has_method("rail_heights"):
				nat.call("set_rail_params", world.RAMP_LENGTH, ModelLibrary.ELEVATION, ModelLibrary.ELEVATED_TRACK,
						world.RAIL_CELL, float(world.CHUNK))
				_rail_nat = nat
	return _rail_nat != null


## M2: world.rail_height for every point (was: the height each one's stock was at) in one native call. The
## chunks it reads are brought up to date first: copied again whenever world.gd's _rail_grid hands back
## another index than the one copied (it builds one when its chunk's entities changed, as rail_height
## would see it), dropped when the chunk is gone.
func _rail_heights_native(points: PackedVector2Array, was: PackedFloat64Array) -> PackedFloat64Array:
	var nat := _rail_nat
	var need: PackedInt32Array = nat.call("rail_chunks_for", points)
	var frame := Engine.get_process_frames()
	var chunks: Dictionary = world.chunks
	for i in range(0, need.size(), 2):
		var c := Vector2i(need[i], need[i + 1])
		_rail_used[c] = frame
		var cv: Object = chunks.get(c)
		var had: Variant = _rail_known.get(c)
		if cv == null:
			if had != null:
				nat.call("clear_rail_chunk", c)
				_rail_known.erase(c)
			continue
		var grid: Dictionary = world._rail_grid(cv)
		if had == null or not is_same(had, grid):
			_upload_rail_chunk(nat, c, grid)
			_rail_known[c] = grid
	if frame - _rail_pruned >= RAIL_PRUNE_FRAMES:
		_rail_pruned = frame
		for c: Vector2i in _rail_used.keys():
			if frame - int(_rail_used[c]) >= RAIL_PRUNE_FRAMES:
				_rail_used.erase(c)
				if _rail_known.has(c):
					_rail_known.erase(c)
					nat.call("clear_rail_chunk", c)
	return nat.call("rail_heights", points, was)


## One chunk's _rail_grid ({cell: [[kind, position, reach squared | direction]]}) into the native copy,
## each cell's entries in their order (the first ramp found decides, as in rail_height).
static func _upload_rail_chunk(nat: RefCounted, c: Vector2i, grid: Dictionary) -> void:
	var cells := PackedInt32Array()
	var entries := PackedFloat64Array()
	for cell: Vector2i in grid:
		var list: Array = grid[cell]
		cells.push_back(cell.x)
		cells.push_back(cell.y)
		cells.push_back(entries.size() / 4)
		cells.push_back(list.size())
		for e: Array in list:
			var at: Vector2 = e[1]
			entries.push_back(float(e[0]))
			entries.push_back(at.x)
			entries.push_back(at.y)
			entries.push_back(float(e[2]))
	nat.call("set_rail_chunk", c, cells, entries)


## M1: the drawn tick from which _drawn_at gives its last place for good (its newest step run on as far
## as it goes), or -INF when it has a single place.
static func _still_from(m: Mover) -> float:
	var n := m.ticks.size()
	if n < 2:
		return -INF
	var span := m.ticks[n - 1] - m.ticks[n - 2]
	return m.ticks[n - 2] + span * (1.5 if m.key_gap <= 4.0 else 1.0)


## M1: every settled mover worked out again (a model change, night).
func _unsettle_all() -> void:
	for m: Mover in _node_movers.values():
		m.settled = false


## A live pack switch can change the gait without changing the mover. The record
## wraps walked distance by the current stride, so sample both encodings at the
## same clock tick and offset the new phase to keep the feet in place.
func _on_stride_changed(unit: int, radians_per_tile: float) -> void:
	var m: Mover = _movers.get(unit)
	if m == null or not m.creature or m.slot < 0:
		return
	m.kind.y = radians_per_tile
	if m.recorded:
		var phase := records.creature_gait(records.state(m.slot)).x
		_write(m, false)
		var shifted := records.creature_gait(records.state(m.slot)).x
		m.kind.x = fposmod(m.kind.x + phase - shifted, TAU)
		_write(m, false)
	if _mv_nat != null:
		_mv_nat.mv_set_slot(unit, m.slot, m.rec_flags, m.kind)


## Re-dresses node movers (vehicles, rolling stock) when active model packs change live in-game.
func models_changed() -> void:
	_refresh_due = true
	_unsettle_all()
	for unit: Variant in _movers.keys():
		var m: Mover = _movers.get(unit)
		if m == null or m.robot or m.creature or m.node == null:
			continue
		var proto: ProtoDB.EntityProto = protos.entity(m.proto_id) if protos != null else null
		if proto == null:
			continue
		var keep := {}
		if m.lights != null:
			keep[m.lights] = true
		for hl: SpotLight3D in m.headlights:
			if hl != null:
				keep[hl] = true
		for lamps: Node3D in train_lights.lamps_of(unit):
			if lamps != null:
				keep[lamps] = true
		vehicles.detach(unit)  # its rig and clips hold these meshes; _dress attaches it to the new ones
		for child: Node in m.node.get_children():
			if not keep.has(child):
				m.node.remove_child(child)
				child.queue_free()
		m.card = null
		m.card_quarter = -1
		m.card_generation = -1
		m.card_run = -1
		m.wheels = []
		m.steers = []
		m.doors = []
		_doors_moving.erase(unit)
		m.headlight_meshes = []
		m.lift_meshes = []
		m.lift_at = Vector2.INF
		m.settled = false
		m.painted = false
		_waiting[unit] = true
		if _model_ready(proto):
			_to_dress[unit] = true


## M1: rails changed in `chunk` (world.gd entities_changed): the rolling stock over it and its neighbours
## (rail_height reads 9 chunks) find their height again.
## It stays awake for RAILS_WAKE_FRAMES: world.gd's _rail_grid may answer from the old grid until then.
func _on_entities_changed(chunk: Vector2i) -> void:
	for m: Mover in _node_movers.values():
		if not m.on_rails:
			continue
		var c := Vector2i(floori(m.node.position.x / 32.0), floori(m.node.position.z / 32.0))
		if absi(c.x - chunk.x) <= 1 and absi(c.y - chunk.y) <= 1:
			m.settled = false
			m.rails_until = Engine.get_process_frames() + RAILS_WAKE_FRAMES


## (build_new_budget) Makes the movers kept as records (_pending), oldest first, within dress_usec (at least
## one a frame; the dressing shares the budget): each as _update makes a new one, at its record's tick.
func _build_pending() -> void:
	var t0 := Time.get_ticks_usec()
	var before := _dressed_usec  # _update adds its inline dressing as it goes: this frame's whole is counted once
	var done := 0
	var frame_f := _frame_f
	_building = true
	for unit in _pending.keys():
		if dress_usec > 0 and done > 0 and before + (Time.get_ticks_usec() - t0) > dress_usec:
			break
		var rec: Array = _pending[unit]
		_pending.erase(unit)
		_frame_f = float(rec[4])
		_update(unit, int(rec[0]), int(rec[1]), int(rec[2]), int(rec[3]))
		done += 1
	_building = false
	_frame_f = frame_f
	if _pending.is_empty():
		_presized = 0
	_dressed_usec = before + (Time.get_ticks_usec() - t0)
	Probing.add("mv_build", t0)


## Dresses the waiting movers whose model is ready (_to_dress), within dress_usec (at least one).
func _dress_some() -> void:
	var t0 := Time.get_ticks_usec()
	var done := 0
	for unit in _to_dress.keys():
		if dress_usec > 0 and done > 0 and Time.get_ticks_usec() - t0 + (_dressed_usec if dress_new_budget else 0) > dress_usec:
			break
		_to_dress.erase(unit)
		if not _waiting.has(unit):
			continue  # gone meanwhile (_end_frame), or dressed by a later update
		var m: Mover = _movers.get(unit)
		var proto: ProtoDB.EntityProto = protos.entity(m.proto_id) if m != null else null
		if proto == null:
			_waiting.erase(unit)
			continue
		if not _model_ready(proto):
			continue  # its model changed under it: listed again when the next one is ready
		_waiting.erase(unit)
		var td := Time.get_ticks_usec()
		_dress(unit, m, proto)
		if m.slot >= 0 and not m.sim:
			_sync_mv_track(m)
		if Probing.on and Time.get_ticks_usec() - td > 5000:
			print("MOVERS slow dress %s (%s): %d ms" % [proto.name, proto.type, (Time.get_ticks_usec() - td) / 1000])
		done += 1
	_dressed_usec += Time.get_ticks_usec() - t0
	Probing.add("mv_dress", t0)


## Moves a mover onto its record: the GPU draws it from now on (robots, walking creatures).
func _to_record(m: Mover, kind: Vector4, flags: int) -> void:
	if m.slot < 0:
		_count_gpu_type(m.type, 1)
	m.slot = records.alloc()
	_sweep.set_slot(m.unit, m.slot)
	m.kind = kind
	m.rec_flags = flags
	_node_movers.erase(m.unit)
	if m.sim:
		if m.sim_heard_tick > 0.0:
			_write_sim(m, true)
	else:
		_write(m, false)
	if m.robot and RobotItems.WORKER_TYPES.has(m.type):
		robot_items.mark_dirty()


## Rolling stock wears the colour its player gave it (H21, Q20), from `tr` cols (`_stock_colors`)
## with fallback to its static record's extra.col.
func _paint(unit: int, m: Mover) -> void:
	if VehiclePaint.handles(m.type):
		_paint_vehicle(unit, m)
		return
	if not m.on_rails or m.card != null or not is_instance_valid(m.node):
		return
	var paint := Color(1.0, 1.0, 1.0, 0.0)
	if _stock_colors.has(unit):
		var sc: Variant = _stock_colors[unit]
		if sc is Color:
			var c: Color = sc
			paint = Color(c.r, c.g, c.b, 1.0 if c.a > 0.0 else 0.0)
	elif world != null:
		var rec = world.entities.get(unit)
		if rec != null and rec.extra is Dictionary and rec.extra.has("col"):
			var arr := Wire.array(rec.extra["col"])
			if arr.size() >= 3:
				paint = Color(int(arr[0]) / 255.0, int(arr[1]) / 255.0, int(arr[2]) / 255.0, 1.0)
	var paint_from := 0.0 if old_train_paint else -1000.0
	var applied := false
	for mi in m.node.find_children("*", "GeometryInstance3D", true, false):
		if not (mi is MeshInstance3D or mi.has_meta(VehicleAnim.VehicleClips.META)):
			continue
		var inst := mi as GeometryInstance3D
		inst.set_instance_shader_parameter("f3d_paint", paint)
		inst.set_instance_shader_parameter("f3d_paint_from", paint_from)
		applied = true
	if applied:
		m.painted = true
		m.painted_color = paint


## A car, tank or spidertron in its colour (vehicle_paint.gd); one that never had a colour is left as it is.
func _paint_vehicle(unit: int, m: Mover) -> void:
	if not _vehicle_colors.has(unit) or m.card != null or not is_instance_valid(m.node):
		return
	var col: Color = _vehicle_colors[unit]
	var bare := col.a <= 0.0
	var paint := Color(1.0, 1.0, 1.0, 0.0) if bare else Color(col.r, col.g, col.b, 1.0)
	var paint_from := -1000.0 if bare else VehiclePaint.from_alpha(col.a)
	for child in m.node.get_children():
		if not (child is MeshInstance3D or child.has_meta(VehicleAnim.VehicleClips.META)):
			continue
		var inst := child as GeometryInstance3D
		inst.set_instance_shader_parameter(&"f3d_paint", paint)
		inst.set_instance_shader_parameter(&"f3d_paint_from", paint_from)
	m.painted = not bare
	m.painted_color = col


## Gives a mover its model: biters and the like go to creatures.gd (their node stays empty), the
## rest get the model's mesh and moving parts under their node, or a mod's picture on a card.
func _dress(unit: int, m: Mover, proto: ProtoDB.EntityProto) -> void:
	m.settled = false
	m.on_rails = ROLLING_STOCK.has(proto.type)
	if m.robot and RobotSwarm.handles(proto.name, proto.type):
		var tr := Time.get_ticks_usec()
		m.bot = robots.add(unit, proto.name)
		_sweep.set_bot(unit, true)
		if m.node.get_parent() == self:
			remove_child(m.node)  # nothing under it to draw or move
		_to_record(m, Vector4(m.bot.phase, 0.0, 0.0, 0.0), robots.flags_for(m.bot))
		robots.place(m.bot, m.slot)
		_sync_sim_charging(m)
		robot_items.mark_dirty()
		Probing.add("mv_d_robot", tr)
		return
	var creature := CreatureModels.walks(proto.name) and ModelLibrary.mesh_for(proto.name) != null
	if not creature:
		if m.node.get_parent() == null:
			add_child(m.node)  # put off by _update (dress_new_budget): drawn from now on
		var tn := Time.get_ticks_usec()
		var made := _make_node(proto)
		Probing.add("mv_d_node", tn)
		for child in made.get_children():
			made.remove_child(child)
			m.node.add_child(child)
			if child.has_meta("card"):
				m.card = child
				_update_card(m, proto, false)
		made.free()
		m.wheels = _wheels_of(m.node)
		m.steers = _steers_of(m.node)
		if m.on_rails:
			train_lights.due = TrainLights.on
			m.doors = WagonDoors.of(m.node)
			m.doors_at = 0.0
			if not m.doors.is_empty():
				_set_doors(m, _doors_open.get(unit, false), true)
		m.headlight_meshes = _headlight_meshes_of(m.node)
		m.lift_meshes = _lift_meshes_of(m.node)
		_lift_at(m)
		for hm in m.headlight_meshes:
			hm.set_instance_shader_parameter("f3d_glow", 0.0)
		if m.lights != null:
			VehicleLights.place_glare(m.lights, m.headlight_meshes)
	if m.robot and m.card == null:  # a card casts its own shadow, as a building's does
		var ts := Time.get_ticks_usec()
		m.shadow = _make_shadow(m.node)
		if m.shadow != null:
			add_child(m.shadow)
		Probing.add("mv_d_shadow", ts)
	if creature:
		m.creature = true
		m.stagger = unit % 6
		# Walking on the GPU from its record where its model can (creatures.gd gait()); else
		# creatures.gd draws it from the node's local transform, moved here every frame. In the tree
		# every move made Godot work out the empty node's global transform: ~4 ms a frame with 500
		# biters attacking on the owner's save. Kept out of the tree, as robots' nodes are.
		if m.node.get_parent() == self:
			remove_child(m.node)
		var gait := creatures.gait(proto.name)
		if gait != Vector2.ZERO:
			var slot := records.alloc()
			creatures.add(unit, proto.name, m.node, slot)
			_to_record_slot(m, slot, Vector4(fposmod(unit * 2.39996, TAU), gait.x, gait.y, 0.0))
		else:
			creatures.add(unit, proto.name, m.node)
	else:
		var ta := Time.get_ticks_usec()
		vehicles.attach(unit, m.node, proto.name)
		Probing.add("mv_d_attach", ta)
	if VehiclePaint.handles(proto.type):  # (m.type is set after a new mover's dressing)
		_paint_vehicle(unit, m)
	else:
		_paint(unit, m)


## Whether the mover's model (or its shared one, mover_model) is ready, asking for it if not.
static func _model_ready(proto: ProtoDB.EntityProto) -> bool:
	if not ModelLibrary.ready(proto.name):
		return false
	if ModelLibrary.mesh_for(proto.name) == null:
		var shared := ModelLibrary.mover_model(proto.name)
		if not shared.is_empty():
			return ModelLibrary.ready(str(shared[0]))
	return true


## A vehicle's meshes drawn with a material lifted whole (Creatures.mark_rigid): the body and its moving
## parts, which all take the ground's height at the vehicle's origin (_lift_at), not their own (a wheel
## turned about its axle has its origin elsewhere), so the parts stay on the body over hills.
static func _lift_meshes_of(node: Node3D) -> Array[GeometryInstance3D]:
	var out: Array[GeometryInstance3D] = []
	for child in node.get_children():
		var mesh := _mesh_of(child)
		if mesh == null or mesh.get_surface_count() == 0 or child.has_meta("card"):
			continue
		var m := mesh.surface_get_material(0) as ShaderMaterial
		if m != null and m.get_shader_parameter("ground_rigid") == true:
			out.append(child as GeometryInstance3D)
	return out


## The mesh a mover's child draws, a clip's (vehicle_clips.gd) from its MultiMesh; null for another node.
static func _mesh_of(child: Node) -> Mesh:
	if child.has_meta(VehicleAnim.VehicleClips.META):
		return (child as MultiMeshInstance3D).multimesh.mesh
	var mi := child as MeshInstance3D
	return mi.mesh if mi != null else null


## Where `m`'s meshes take the ground's height from (factorio_material.gdshaderinc f3d_lift_at): its
## origin, sent again only once it has moved.
func _lift_at(m: Mover) -> void:
	var at := Vector2(m.node.position.x, m.node.position.z)
	if at.distance_squared_to(m.lift_at) < 0.0001:
		return
	m.lift_at = at
	var v := Vector3(at.x, 1.0, at.y)
	for mi in m.lift_meshes:
		if is_instance_valid(mi):
			mi.set_instance_shader_parameter(&"f3d_lift_at", v)


func _make_node(proto: ProtoDB.EntityProto) -> Node3D:
	var root := Node3D.new()
	var mi := MeshInstance3D.new()
	var mesh := ModelLibrary.mesh_for(proto.name)
	var shared := ModelLibrary.mover_model(proto.name) if mesh == null else []
	if not shared.is_empty():
		mesh = ModelLibrary.mesh_for(str(shared[0]))
		if mesh != null:
			mi.scale = Vector3.ONE * float(shared[1])
	# Lifted whole onto the hills (Creatures.mark_rigid); not trains (their length rides the rails' hills)
	# nor spidertrons and pentapods (legs stretched to their feet).
	var rigid := not (ROLLING_STOCK.has(proto.type) or proto.type == "spider-vehicle" or proto.type == "spider-unit")
	if mesh != null:
		mi.mesh = mesh
		var painted := VehiclePaint.handles(proto.type)
		if painted:
			VehiclePaint.mark(proto.name, mesh)
		if rigid:
			Creatures.mark_rigid(mesh)
		# Moving parts (a car's or tank's turret, the artillery wagon's cannon) drawn at rest:
		# their meshes are in model space, so they sit where the model has them.
		for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(proto.name):
			if painted:
				VehiclePaint.mark(proto.name, part.mesh)
			if rigid:
				Creatures.mark_rigid(part.mesh)
			if VehicleAnim.VehicleClips.plays(part, proto.type):
				root.add_child(VehicleAnim.VehicleClips.node(part, proto.type))
				continue
			var part_mi := MeshInstance3D.new()
			part_mi.mesh = part.mesh
			part_mi.set_meta("part", part)  # vehicle_anim.gd moves the rest
			if part.kind.begins_with("wheel"):
				part_mi.set_meta("wheel", part)
			elif part.kind == "steer_front":
				part_mi.set_meta("steer", part)
			elif part.kind == "turret_head":
				part_mi.set_meta("turret_head", part)  # turned by turrets.gd
			elif part.kind == "turret_barrel":
				part_mi.set_meta("turret_barrel", part)
			elif part.kind == "turret_coax":
				part_mi.set_meta("turret_coax", part)
			elif part.kind == "headlight":
				part_mi.set_meta("headlight", part)
			root.add_child(part_mi)
	elif SpriteStandins.in_use():
		# A mod's car, unit or wagon: its own picture (_update_card), as chunk_view.gd draws a mod's
		# building, never a box; nothing while it is composed or when it has neither picture nor icon.
		mi.set_meta("card", true)
	else:
		var height := Visuals.height_for(proto)
		mi.mesh = Visuals.box_mesh()
		mi.transform = Visuals.placeholder_transform(proto, Vector2.ZERO, 0, height)
		mi.material_override = _material_for(proto)
	root.add_child(mi)
	return root


## A card mover's picture: that of the nearest of its four directions (the bridge's list keeps a
## rotated sprite's north, east, south and west), the card kept facing Factorio's camera however the
## mover turns (SpriteStandins.transform), its frames stepping only while it moves (a mod's car
## drives, a mod's biter runs; standing still Factorio holds them on one frame).
func _update_card(m: Mover, proto: ProtoDB.EntityProto, moving: bool) -> void:
	var yaw := m.node.rotation.y
	var quarter := posmod(roundi(-yaw / TAU * 4.0), 4)  # orientation = -yaw / TAU (Visuals.orientation_yaw)
	if quarter != m.card_quarter or m.card_generation != SpriteStandins.generation:
		if proto == null:
			proto = protos.entity(m.proto_id)
		if proto != null:
			var mesh := SpriteStandins.card(proto.name, quarter * 4, proto.size(), proto.type)
			# The picture it has stays while the new direction's is composed (no blink).
			if mesh != null or not SpriteStandins.coming(proto.name, quarter * 4):
				m.card.mesh = mesh
		m.card_quarter = quarter
		m.card_generation = SpriteStandins.generation
	m.card.basis = Basis(Vector3.UP, -yaw) * SpriteStandins.transform(Vector2.ZERO).basis
	var run := 1 if moving else 0
	if run != m.card_run:
		m.card_run = run
		m.card.set_instance_shader_parameter("f3d_card_run", Vector2(run, float(posmod(m.unit * 7919, 1000)) / 1000.0))


## Wheel parts (`anim_wheel_*`) of a mover's model, found under its node.
func _wheels_of(root: Node3D) -> Array:
	var out: Array = []
	for child in root.get_children():
		if child.has_meta("wheel"):
			var part: ModelLibrary.AnimPart = child.get_meta("wheel")
			# Fold the drive into radius and initial angle once. The existing distance
			# integrator still owns reversals, differential turns and teleport rejection.
			var radius := part.wheel_radius()
			var steer := part.kind == "wheel_front"
			var roll := 0.0
			var config := part.animation
			if not config.is_empty():
				var speed := float(config.get("speed", 1.0))
				if config.has("period"):
					radius = VehicleAnim.Anim.PREVIEW_ROLL_SPEED * float(config.period) / TAU
				radius = radius / speed if speed != 0.0 else INF
				roll = float(config.get("phase", 0.0)) * TAU
				if config.get("mode") == "still":
					radius = INF
					roll = 0.0
					steer = false
				if roll != 0.0:
					(child as MeshInstance3D).transform = part.turned(roll)
			out.append([child, part, radius, steer, roll])
	return out


func _steers_of(root: Node3D) -> Array:
	var out: Array = []
	for child in root.get_children():
		if child.has_meta("steer"):
			var part: ModelLibrary.AnimPart = child.get_meta("steer")
			var cfg := part.animation
			if cfg.get("mode") != "still":
				# The stock steering limit is 0.6 rad. A pack can choose its own linkage throw.
				var gain := float(cfg.get("speed", 1.0)) * float(cfg.get("angle", 0.6)) / 0.6
				out.append([child, part, gain, part.pivot.affine_inverse()])
	return out


func _headlight_meshes_of(root: Node3D) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for child in root.get_children():
		if child.has_meta("headlight") and child is MeshInstance3D:
			out.append(child as MeshInstance3D)
	return out


## Wheels roll with the distance driven (backwards when reversing) and a car's front wheels
## steer into its turn. Tank tracks roll differentially when turning; front fenders follow `steer`.
func _roll_wheels(m: Mover, moved: Vector3, turned: float, delta: float) -> void:
	var forward := -m.node.global_transform.basis.z
	var distance := moved.dot(forward)
	if absf(distance) > 2.0:
		distance = 0.0  # a jump (teleport, new surface)
	# Steering from how fast it turns for the distance covered (a 1.66-tile wheelbase).
	var goal := 0.0
	if absf(distance) > 0.0005:
		goal = clampf(turned / distance * 1.66, -0.6, 0.6)
	m.steer = lerpf(m.steer, goal, 1.0 - exp(-delta * 6.0))
	for w in m.wheels:
		var mi: MeshInstance3D = w[0]
		var part: ModelLibrary.AnimPart = w[1]
		var wdist := distance
		if VehicleAnim.enhanced and part.kind == "wheel_track":
			wdist = distance + turned * part.pivot.origin.x
		# Each wheel's own turn, the distance over its radius, wrapped at a whole turn of that wheel
		# (one turn for them all, wrapped at TAU, made a wheel of another size jump at each wrap).
		var roll := fposmod(float(w[4]) - wdist / float(w[2]), TAU)
		w[4] = roll
		var turn := Basis(part.axis, roll)  # about its axle (X): the top turns forward going forward
		if w[3]:
			turn = Basis(Vector3.UP, m.steer) * turn
		mi.transform = part.pivot * Transform3D(turn, Vector3.ZERO) * part.pivot.affine_inverse()
	for s in m.steers:
		var smi: MeshInstance3D = s[0]
		var spart: ModelLibrary.AnimPart = s[1]
		if VehicleAnim.enhanced:
			var turn := Basis(spart.axis, m.steer * float(s[2]))
			smi.transform = spart.pivot * Transform3D(turn, Vector3.ZERO) * s[3]
		else:
			smi.transform = Transform3D.IDENTITY


## As _to_record, with the slot already handed out (creatures.gd needs it before the first record).
func _to_record_slot(m: Mover, slot: int, kind: Vector4) -> void:
	if m.slot < 0:
		_count_gpu_type(m.type, 1)
	m.slot = slot
	_sweep.set_slot(m.unit, slot)
	m.kind = kind
	m.rec_flags = 0
	_node_movers.erase(m.unit)
	_write(m, false)


func _free(m: Mover) -> void:
	_locos.erase(m.unit)
	train_lights.gone(m.unit)
	_doors_moving.erase(m.unit)
	helicopters.gone(m.unit)
	planes.gone(m.unit)
	if loco_light_pool:
		_release_headlights(m)
	if m._nat != null:
		m._nat.mv_unregister(m.unit)
		m._nat = null
	if m.slot >= 0:
		_count_gpu_type(m.type, -1)
		records.release(m.slot)
		m.slot = -1
		_sweep.set_slot(m.unit, -1)
	if m.bot != null:
		_leave_grid(m)
	m.node.queue_free()
	if m.bot != null:
		robots.remove(m.bot)
		m.bot = null
		_sweep.set_bot(m.unit, false)
	if m.shadow != null:
		m.shadow.queue_free()


## A robot's drop shadow: its meshes flattened onto the ground in a see-through black. The robot
## itself then casts no lit shadow, so there's one shadow, where Factorio draws it. (Robots the swarm
## draws have robot_shadow.gdshader's.) Lifted onto an add-on's hills in its shader, as the robot is.
func _make_shadow(node: Node3D) -> Node3D:
	var root: Node3D = null
	if _shadow_material == null:
		_shadow_material = GroundHeight.mark_material(SHADOW_COLOR, false)
	for child in node.get_children():
		var mi := child as MeshInstance3D
		if mi == null or mi.mesh == null:
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if root == null:
			root = Node3D.new()
		var flat := MeshInstance3D.new()
		flat.mesh = mi.mesh
		flat.transform = Transform3D(Basis.from_scale(Vector3(1.0, 0.01, 1.0)), Vector3.ZERO) * mi.transform
		flat.material_override = _shadow_material
		flat.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(flat)
	return root


func _material_for(proto: ProtoDB.EntityProto) -> Material:
	if not _materials.has(proto.id):
		var color := proto.color
		if ENEMY_TYPES.has(proto.type):
			color = Color(0.75, 0.25, 0.2)  # enemies
		_materials[proto.id] = Visuals.solid_material(color)
	return _materials[proto.id]


## Simulated worker robots (`rb`, WIRE_VERSION >= 4): drives flight legs, transitions and orbits on
## the GPU (`MoverRecords.write_sim`) without waiting for 20-tick Factorio limbo position jumps.
func handle_robots(msg: Dictionary) -> void:
	var k := int(msg.get("k", 0))
	var part := int(msg.get("part", 1))
	var snap := int(msg.get("snap", 0)) == 1
	var sm := int(msg.get("sm", 1000))
	robot_speed_mult = maxf(float(sm) / 1000.0, 0.001)
	clock.tick_heard(float(k))
	var g_list: Variant = msg.get("g")
	var u_list: Variant = msg.get("u")
	var stride := WireDecode.RB_STRIDE
	var has_gone: bool = (WireDecode.packed(g_list) or g_list is Array) and g_list.size() > 0
	_read_args()
	if not _sim_queue.is_empty() and snap and part == 1:
		_drain_sim(true)  # the snapshot's sweep must not be overtaken by older waiting updates
	if has_gone:
		for u in g_list:
			_remove_sim(int(u), true)
			if not _sim_queue.is_empty():
				_sim_removed[int(u)] = _sim_serial  # records of it queued before this are skipped
	var present := {}
	var ing := _unpack_native()
	if snap and part == 1:
		if ing != null and (WireDecode.packed(u_list) or u_list is Array):
			for pu in ing.rb_units(u_list, stride):
				present[int(pu)] = true
		elif WireDecode.packed(u_list):
			var n_packed: int = u_list.size() - stride + 1
			var i := 0
			while i < n_packed:
				present[int(u_list[i])] = true
				i += stride
		elif u_list is Array:
			var arr: Array = u_list
			var n_arr := arr.size() - stride + 1
			var i := 0
			while i < n_arr:
				present[int(arr[i])] = true
				i += stride
		for unit in _sim_movers.keys():
			if not present.has(unit):
				_remove_sim(int(unit), false)
	if not (WireDecode.packed(u_list) or u_list is Array):
		return
	if not sim_budget or sim_usec <= 0:
		_run_sim_records(u_list, 0, float(k), 0, 0, 0)
		return
	if not _sim_queue.is_empty():
		# Older records still wait: this message runs behind them (their order is the game's).
		_queue_sim(u_list, 0, k)
		return
	var stop := _run_sim_records(u_list, 0, float(k), Time.get_ticks_usec() + sim_usec, 1, 0)
	if stop < u_list.size() - stride + 1:
		_queue_sim(u_list, stop, k)


## `rb` records of `list` from index `from`, each through _update_sim, until `until` (a ticks_usec time; 0: no
## limit) has passed and `min_n` records have run (records skipped as removed count); returns the index where it
## stopped (past the last record when all ran). `serial` > 0: a queued message's number, its records of units
## `g` removed since (_sim_removed) are skipped.
func _run_sim_records(list: Variant, from: int, k: float, until: int, min_n: int, serial: int) -> int:
	var stride := WireDecode.RB_STRIDE
	var n: int = list.size() - stride + 1
	var i := from
	var done := 0
	while i < n:
		var unit := int(list[i])
		if serial > 0 and int(_sim_removed.get(unit, 0)) >= serial:
			pass
		else:
			_update_sim(unit, int(list[i + 1]), int(list[i + 2]),
				int(list[i + 3]), int(list[i + 4]), int(list[i + 5]), int(list[i + 6]),
				int(list[i + 7]), int(list[i + 8]), int(list[i + 9]), int(list[i + 10]), k)
		i += stride
		done += 1
		if until > 0 and i < n and done >= min_n and Time.get_ticks_usec() >= until:
			break
	return i


@warning_ignore("integer_division")
func _queue_sim(list: Variant, from: int, k: int) -> void:
	var recs: int = (list.size() - from) / WireDecode.RB_STRIDE
	if recs <= 0:
		return
	_sim_serial += 1
	_sim_queue.append([list, from, k, _frame, _sim_serial])
	_sim_queued += recs
	sim_deferred += recs


## The waiting `rb` records, oldest message first, within sim_usec, and at least the share that keeps the oldest
## within SIM_MAX_AGE frames (all of them with `all`).
@warning_ignore("integer_division")
func _drain_sim(all := false) -> void:
	if _sim_queue.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var until := 0 if (all or sim_usec <= 0) else t0 + sim_usec
	var oldest: Array = _sim_queue[0]
	var left_frames := maxi(1, SIM_MAX_AGE - (_frame - int(oldest[3])))
	var must := (_sim_queued + left_frames - 1) / left_frames
	while not _sim_queue.is_empty():
		var q: Array = _sim_queue[0]
		var list: Variant = q[0]
		var from: int = q[1]
		var stop := _run_sim_records(list, from, float(q[2]), until, must, int(q[4]))
		var ran: int = (stop - from) / WireDecode.RB_STRIDE
		must -= ran
		_sim_queued = maxi(0, _sim_queued - ran)
		if stop < list.size() - WireDecode.RB_STRIDE + 1:
			q[1] = stop
			break
		_sim_queue.pop_front()
		if not _sim_removed.is_empty() and not _sim_queue.is_empty():
			# Removals older than the new head skip nothing any more (every queued serial is above them).
			var head_serial := int((_sim_queue[0] as Array)[4])
			for ru in _sim_removed.keys():
				if int(_sim_removed[ru]) < head_serial:
					_sim_removed.erase(ru)
		if until > 0 and must <= 0 and Time.get_ticks_usec() >= until:
			break
	if _sim_queue.is_empty():
		_sim_queued = 0
		_sim_removed.clear()
	Probing.add("mv_sim_drain", t0)


## This layer's MoversNative for mv_unpack / rb_units, or null (`--native-movers-ingest=off`, no library).
func _unpack_native() -> RefCounted:
	if not native_ingest:
		return null
	if not _ing_nat_tried:
		_ing_nat_tried = true
		if MoverRecords.NativeLibrary.ensure() and ClassDB.class_exists(&"MoversNative"):
			var nat: RefCounted = ClassDB.instantiate(&"MoversNative")
			if nat != null and nat.has_method("mv_unpack") and nat.has_method("rb_units"):
				_ing_nat = nat
	return _ing_nat


func _remove_sim(unit: int, allow_dock := true) -> void:
	var m: Mover = _sim_movers.get(unit)
	if m == null:
		return
	var may_dock := allow_dock and dock_anim_enabled and m.robot and m.type == "construction-robot" \
		and (m.sim_flags & RB_RETURNING) != 0 and not m.fogged and m.sim_follow_unit != 0
	if may_dock:
		_start_dock_anim(m)
	remove(unit)


func docking_count() -> int:
	return _docking.size()


func _free_dock_anim(d: DockAnim) -> void:
	if is_instance_valid(d.node):
		if d.node.is_inside_tree():
			d.node.queue_free()
		else:
			d.node.free()
	if is_instance_valid(d.shadow):
		if d.shadow.is_inside_tree():
			d.shadow.queue_free()
		else:
			d.shadow.free()


func _free_docking() -> void:
	for d: DockAnim in _docking:
		_free_dock_anim(d)
	_docking.clear()


func _sim_speed_for(proto_id: int, proto_type: String, flags: int) -> float:
	var entry: Variant = eprops.get(proto_id)
	var x: Dictionary = entry.get("x", {}) if entry is Dictionary else {}
	var default_spd := 0.06 if proto_type == "construction-robot" else 0.05
	var base_spd := float(x.get("spd", default_spd))
	var low_mult := float(x.get("low", 0.2))
	var mult := low_mult if (flags & RB_LOW_E) != 0 else 1.0
	return maxf(0.001, base_spd * robot_speed_mult * mult)


func _update_sim(unit: int, proto_id: int, t0: int, sx_i: int, sy_i: int,
		tx_i: int, ty_i: int, nx_i: int, ny_i: int, ori_i: int, flags: int, heard_k: float) -> void:
	if unit == puppet_unit:
		return
	var proto: ProtoDB.EntityProto = protos.entity(proto_id) if protos != null else null
	if proto == null:
		return
	var sx := sx_i / 256.0
	var sy := sy_i / 256.0
	var tx := tx_i / 256.0
	var ty := ty_i / 256.0
	var state := flags & 7
	var rec_snap := (flags & RB_SNAP) != 0
	var m: Mover = _movers.get(unit)
	var is_new := m == null
	var now := clock.tick if clock.tick >= 0.0 else heard_k
	var prev_pos := Vector3(sx, Visuals.flying_height(proto.type), sy)
	var had_prev := false
	if m != null and m.recorded and not rec_snap:
		prev_pos = _drawn_now(m)
		had_prev = true
	elif m != null and not is_new and not rec_snap:
		prev_pos = m.node.position
		had_prev = true
	if m == null:
		m = Mover.new()
		m.unit = unit
		m.node = Node3D.new()
		m.node.position = prev_pos
		m.robot = ROBOT_TYPES.has(proto.type)
		m.type = proto.type
		m.height = Visuals.flying_height(proto.type)
		m.proto_id = proto_id
		m.sim = true
		m.yaw_goal = Visuals.orientation_yaw(float(ori_i) / 1000.0)
		m.node.rotation.y = m.yaw_goal
		add_child(m.node)
		_movers[unit] = m
		_sim_put(m)
		_node_movers[unit] = m
		_count_type(proto.type, 1)
		if _model_ready(proto):
			_dress(unit, m, proto)
		else:
			_waiting[unit] = true
	elif m.proto_id != proto_id:
		_count_type(m.type, -1)
		_count_type(proto.type, 1)
		m.type = proto.type
		m.height = Visuals.flying_height(proto.type)
		m.proto_id = proto_id
	if m._nat != null:
		m._nat.mv_unregister(unit)
		m._nat = null
	if state == RB_FOLLOW and (flags & RB_RETURNING) != 0 and _is_self_owner(nx_i) and avatar != null and avatar.vehicle == 0:
		m.height = Visuals.flying_height(m.type) + avatar.drawn_lift()
	else:
		m.height = Visuals.flying_height(m.type)
	var v := _sim_speed_for(proto_id, m.type, flags)
	var start := Vector2(sx, sy)
	var end1 := Vector2(tx, ty)
	var end2 := Vector2(nx_i / 256.0, ny_i / 256.0)
	var prev_hover := m.sim_hover_still
	var prev_state := m.sim_state
	var prev_start := m.sim_start
	var prev_t_end := maxf(m.sim_t_arr1, m.sim_t_arr2)
	var prev_end1 := m.sim_end1
	var prev_orbit_r := m.sim_orbit_r
	var prev_orbit_rate := m.sim_orbit_rate
	var prev_orbit_phase := m.sim_orbit_phase
	var prev_t0 := m.sim_t0

	m.sim = true
	_sim_put(m)
	m.sim_state = state
	if is_new or (state == RB_HOVER and flags & RB_CHARGING == 0):
		m.sim_home = start
	elif m.sim_home.distance_squared_to(start) > 1.0:
		m.sim_home = Vector2.INF  # away from it: a leg sent now starts mid-flight or at another place
	if (flags & RB_REPAIRING) != (m.sim_flags & RB_REPAIRING):
		SoundNotes.mending(m.unit, m.proto_id, (flags & RB_REPAIRING) != 0)
	m.sim_flags = flags
	m.sim_speed = v
	m.sim_ori = Visuals.orientation_yaw(float(ori_i) / 1000.0)
	m.fixed = Vector2i(sx_i, sy_i)
	m.sim_heard_tick = heard_k
	_sweep.set_heard(unit, heard_k)
	var follow_t0 := float(t0)
	if state == RB_FOLLOW:
		m.sim_follow_unit = nx_i
		_follow_movers[unit] = m
		var follow_tgt := _follow_target_pos(m)
		if follow_tgt != Vector2.INF:
			end1 = follow_tgt
		end2 = end1
		if had_prev and not is_new and not rec_snap and prev_state == RB_FOLLOW:
			start = Vector2(prev_pos.x, prev_pos.z)
			if now >= 0.0:
				follow_t0 = now
			had_prev = false
	else:
		m.sim_follow_unit = 0
		_follow_movers.erase(unit)

	if state == RB_HOVER:
		m.sim_t0 = float(t0)
		m.sim_start = start
		m.sim_end1 = start
		m.sim_end2 = start
		m.sim_t_arr1 = float(t0)
		m.sim_t_arr2 = float(t0)
		if not is_new and not rec_snap and prev_state == RB_HOVER and start.distance_to(prev_start) < 0.5:
			m.sim_hover_still = minf(maxf(now - prev_t_end, 0.0) + prev_hover, 600.0)
		else:
			m.sim_hover_still = 0.0
	elif state == RB_ORBIT:
		m.sim_hover_still = 0.0
		m.sim_follow_unit = nx_i
		m.sim_end1 = end1
		m.sim_end2 = end1
		if not is_new and not rec_snap and prev_state == RB_ORBIT and end1.distance_to(prev_end1) < 0.25:
			m.sim_t0 = prev_t0
			m.sim_start = prev_start
			m.sim_t_arr1 = prev_t0
			m.sim_t_arr2 = prev_t0
			m.sim_orbit_r = prev_orbit_r
			m.sim_orbit_rate = prev_orbit_rate
			m.sim_orbit_phase = prev_orbit_phase
		else:
			m.sim_t0 = float(t0)
			m.sim_start = start
			m.sim_t_arr1 = float(t0)
			m.sim_t_arr2 = float(t0)
			var r_orb := clampf(start.distance_to(end1), 1.2, 4.5)
			var d_vec := start - end1
			m.sim_orbit_r = r_orb
			m.sim_orbit_phase = atan2(d_vec.y, d_vec.x) if d_vec.length_squared() > 1e-4 else float(posmod(unit, 64)) * (TAU / 64.0)
			var dir_sgn := 1.0 if (unit & 1) == 0 else -1.0
			m.sim_orbit_rate = clampf(v / r_orb, 0.01, 0.15) * dir_sgn
	else:
		m.sim_hover_still = 0.0
		m.sim_t0 = follow_t0 if state == RB_FOLLOW else float(t0)
		m.sim_start = start
		m.sim_end1 = end1
		m.sim_end2 = end2
		var d1 := start.distance_to(end1)
		m.sim_t_arr1 = m.sim_t0 + (d1 / v if d1 > 1e-4 else 0.0)
		if (flags & RB_HAS_NEXT) != 0 and state == RB_FLY_TARGET:
			var d2 := end1.distance_to(end2)
			m.sim_t_arr2 = m.sim_t_arr1 + (d2 / v if d2 > 1e-4 else 0.0)
		else:
			m.sim_t_arr2 = m.sim_t_arr1

	var new_pos2 := _eval_sim_pos_at(m, now)
	var err := Vector2.ZERO
	if had_prev and not is_new and not rec_snap:
		err = Vector2(prev_pos.x - new_pos2.x, prev_pos.z - new_pos2.y)
		if err.length() > SIM_BLEND_MAX:
			err = Vector2.ZERO
	m.sim_err = err
	m.sim_t_write = now
	m.target = Vector3(new_pos2.x + err.x, m.height, new_pos2.y + err.y)
	_sweep.forget_target(m.unit)
	if m.slot >= 0:
		_write_sim(m, is_new or rec_snap)
	else:
		_sync_sim_charging(m)


func _eval_sim_pos_at(m: Mover, at_tick: float) -> Vector2:
	if m.sim_state == RB_ORBIT:
		var ang := m.sim_orbit_phase + maxf(at_tick - m.sim_t0, 0.0) * m.sim_orbit_rate
		return m.sim_end1 + Vector2(cos(ang), sin(ang)) * m.sim_orbit_r
	if at_tick < m.sim_t_arr1 and m.sim_t_arr1 > m.sim_t0 + 1e-4:
		var f := clampf((at_tick - m.sim_t0) / (m.sim_t_arr1 - m.sim_t0), 0.0, 1.0)
		return m.sim_start.lerp(m.sim_end1, f)
	if m.sim_t_arr2 > m.sim_t_arr1 + 1e-4 and at_tick < m.sim_t_arr2:
		var f := clampf((at_tick - m.sim_t_arr1) / (m.sim_t_arr2 - m.sim_t_arr1), 0.0, 1.0)
		return m.sim_end1.lerp(m.sim_end2, f)
	if m.sim_t_arr2 > m.sim_t_arr1 + 1e-4:
		return m.sim_end2
	return m.sim_end1


func _sim_leg_yaws(m: Mover) -> Vector2:
	var leg1_yaw := m.sim_ori
	var v1 := m.sim_end1 - m.sim_start
	if m.sim_state != RB_HOVER and m.sim_state != RB_ORBIT and v1.length_squared() > 1e-4:
		leg1_yaw = atan2(-v1.x, -v1.y)
	var leg2_yaw := leg1_yaw
	if (m.sim_flags & RB_HAS_NEXT) != 0 and m.sim_t_arr2 > m.sim_t_arr1 + 1e-4:
		var v2 := m.sim_end2 - m.sim_end1
		if v2.length_squared() > 1e-4:
			leg2_yaw = atan2(-v2.x, -v2.y)
	return Vector2(leg1_yaw, leg2_yaw)


func _write_sim(m: Mover, snap_yaw: bool) -> void:
	var now := clock.tick if clock.tick >= 0.0 else m.sim_t0
	var yaw0 := m.node.rotation.y
	var c0 := 0.0
	var c1 := 1.0 if (not m.recorded and m.bot != null and m.type == "logistic-robot" and (m.sim_flags & RB_CARGO) != 0) else 0.0
	if m.recorded:
		yaw0 = records.yaw_at(m.slot, now)
		if m.bot != null:
			var carry := records.robot_carry(m.slot)
			c0 = carry.x
			c1 = carry.y
	var yaws := _sim_leg_yaws(m)
	var on_leg2 := now >= m.sim_t_arr1 and m.sim_t_arr2 > m.sim_t_arr1 + 1e-4
	if snap_yaw:
		if m.sim_state == RB_ORBIT:
			var ang := m.sim_orbit_phase + maxf(now - m.sim_t0, 0.0) * m.sim_orbit_rate
			var sgn := 1.0 if m.sim_orbit_rate >= 0.0 else -1.0
			yaw0 = atan2(sin(ang) * sgn, -cos(ang) * sgn)
		else:
			yaw0 = yaws.y if on_leg2 else yaws.x
	var leg1_yaw := yaw0 if (not snap_yaw and on_leg2) else yaws.x
	var flags := (m.rec_flags & ~(MoverRecords.CARGO | MoverRecords.SIM_WORKING | MoverRecords.SIM_ORBIT | MoverRecords.SIM_NEXT_CARGO | MoverRecords.HIDDEN)) | MoverRecords.SIMULATED
	var has_cargo := (m.sim_flags & RB_CARGO) != 0
	var next_cargo := (m.sim_flags & RB_NEXT_CARGO) != 0
	if has_cargo:
		flags |= MoverRecords.CARGO
	if next_cargo:
		flags |= MoverRecords.SIM_NEXT_CARGO
	if (m.sim_flags & RB_WORKING) != 0:
		flags |= MoverRecords.SIM_WORKING
	if m.sim_state == RB_ORBIT:
		flags |= MoverRecords.SIM_ORBIT
	if m.fogged:
		flags |= MoverRecords.HIDDEN
	m.rec_flags = flags
	if m.bot != null:
		m.bot.cargo = has_cargo
		m.bot.hidden = m.fogged
	m.recorded = true
	_sweep.set_recorded(m.unit, true)
	m.yaw_goal = yaws.y if ((m.sim_flags & RB_HAS_NEXT) != 0 and now >= m.sim_t_arr1 and m.sim_t_arr2 > m.sim_t_arr1 + 1e-4) else yaws.x
	var bob_phase := m.bot.phase if m.bot != null else 0.0
	records.write_sim(m.slot, m.sim_start, m.sim_end1, m.sim_end2, m.sim_err,
		m.sim_t0, m.sim_t_arr1, m.sim_t_arr2, flags, m.height, now,
		yaw0, leg1_yaw, yaws.y, c0, c1, bob_phase,
		m.sim_orbit_r, m.sim_orbit_rate, m.sim_orbit_phase, SIM_BLEND_DECAY,
		m.sim_hover_still, m.sim_speed)
	if m.bot != null:
		_place_in_grid(m)
	if _fogging:
		_fog_check(m)
	_sync_sim_charging(m)


func _is_sim_charging(m: Mover) -> bool:
	if not m.sim or m.fogged or (m.sim_flags & RB_CHARGING) == 0:
		return false
	if m.sim_state == RB_HOVER:
		return true
	if m.sim_state == RB_FOLLOW:
		return m.sim_start.distance_to(m.sim_end1) <= 2.2
	return false


func _sync_sim_charging(m: Mover) -> void:
	var chg := _is_sim_charging(m)
	if chg and not m.sim_charging:
		m.charge_fx = randf_range(0.0, 0.08)
		var at: Variant = position_of(m.unit) if m.sim_met else null
		if at is Vector3:
			SoundNotes.note(m.proto_id, "ch", at)
	m.sim_charging = chg
	m.sim_met = m.sim and not m.fogged
	if m.bot != null:
		robots.set_charging(m.bot, chg)


func _eval_sim_node(m: Mover, at_tick: float, rate_val: float, delta: float, turn_t: float) -> Array:
	var r := maxf(rate_val, 1.0)
	var since := maxf(at_tick - m.sim_t_write, 0.0) / r
	var yaws := _sim_leg_yaws(m)
	var target_yaw := yaws.x
	var speed_tpt := 0.0
	if m.sim_state == RB_ORBIT:
		var ang := m.sim_orbit_phase + maxf(at_tick - m.sim_t0, 0.0) * m.sim_orbit_rate
		var sgn := 1.0 if m.sim_orbit_rate >= 0.0 else -1.0
		target_yaw = atan2(sin(ang) * sgn, -cos(ang) * sgn)
		speed_tpt = absf(m.sim_orbit_r * m.sim_orbit_rate)
	elif at_tick < m.sim_t_arr1 and m.sim_t_arr1 > m.sim_t0 + 1e-4:
		speed_tpt = m.sim_speed
	elif m.sim_t_arr2 > m.sim_t_arr1 + 1e-4 and at_tick < m.sim_t_arr2:
		speed_tpt = m.sim_speed
		target_yaw = yaws.y
	elif m.sim_t_arr2 > m.sim_t_arr1 + 1e-4:
		target_yaw = yaws.y
	var p2 := _eval_sim_pos_at(m, at_tick) + m.sim_err * exp(-SIM_BLEND_DECAY * since)
	var pos := Vector3(p2.x, m.height, p2.y)
	m.target = pos
	var yaw := lerp_angle(m.node.rotation.y, target_yaw, turn_t)
	return [pos, yaw, speed_tpt * r * delta]


## A slice of the simulated robots a frame (RobotSweepNative.sweep, in C++): those quiet too long removed, the
## recorded ones' grid cells kept up to date from their records (positions as records.batch_positions reads them), and every one checked against the fog while it is
## on. A robot's target is only brought up to date when its cell changes or the fog needs it (no other reader).
func _sim_grid_sweep() -> void:
	if _sim_movers.is_empty():
		return
	var tq := Time.get_ticks_usec()
	var cl := records.clocks()
	var r: Array = _sweep.sweep(clock.newest, SIM_EXPIRE_TICKS, SIM_GRID_SLICE, GRID, _fogging, records._store,
		MoverRecords.native(), records._data_cache, cl.x, cl.y, records.rate)
	Probing.add("mvx_sw_native", tq)
	tq = Time.get_ticks_usec()
	for unit: int in r[0]:
		_remove_sim(unit)
	var units: PackedInt64Array = r[1]
	var at: PackedVector3Array = r[2]
	for j in units.size():
		var m: Mover = _sim_movers.get(units[j])
		if m == null:
			continue
		m.target = at[j]
		if m.bot != null:
			_place_in_grid(m)
		if _fogging:
			_fog_check(m)
	Probing.add("mvx_sw_place", tq)


## A unit simulated from now on, told to the sweep's copy with its fields now.
func _sim_put(m: Mover) -> void:
	_sim_movers[m.unit] = m
	_sweep.put(m.unit, m.slot, m.recorded, m.sim_heard_tick, m.bot != null, m.cell)


static func _make_sweep() -> RefCounted:
	MoverRecords.native()  # (loads the native library)
	return ClassDB.instantiate(&"RobotSweepNative")


func _is_self_owner(owner_unit: int) -> bool:
	return owner_unit != 0 and (owner_unit == puppet_unit or (driven != 0 and owner_unit == driven))


func _follow_target_pos(m: Mover) -> Vector2:
	if m.sim_follow_unit == 0:
		return Vector2.INF
	if _is_self_owner(m.sim_follow_unit):
		if avatar != null:
			return Vector2(avatar.position.x, avatar.position.z)
		if avatar_pos != Vector3.ZERO:
			return Vector2(avatar_pos.x, avatar_pos.z)
	var tp: Variant = position_of(m.sim_follow_unit)
	if tp is Vector3:
		var v: Vector3 = tp
		return Vector2(v.x, v.z)
	return Vector2.INF


func _owner_dock_points(owner_unit: int, fallback_pos: Vector3) -> Dictionary:
	var hover := Vector3(fallback_pos.x, maxf(fallback_pos.y, Visuals.flying_height("construction-robot") + 0.35), fallback_pos.z)
	var end := Vector3(fallback_pos.x, 0.95, fallback_pos.z)
	if _is_self_owner(owner_unit):
		if avatar == null and avatar_pos == Vector3.ZERO:
			return {"hover": hover, "end": end}
		var base: Vector3 = avatar.position if avatar != null else avatar_pos
		var h_base: float = base.y + DOCK_HOVER_H
		var on_foot := avatar != null and avatar.vehicle == 0
		if on_foot:
			var mech_extra: float = avatar.drawn_lift() + (0.45 if avatar.is_mech() else 0.0)
			h_base = maxf(h_base, base.y + DOCK_HOVER_H + mech_extra)
		elif owner_unit != puppet_unit:
			var vp: Variant = position_of(owner_unit)
			if vp is Vector3:
				base = vp
				h_base = maxf(base.y + DOCK_HOVER_H, Visuals.flying_height("construction-robot") + 0.4)
		hover = Vector3(base.x, maxf(h_base, Visuals.flying_height("construction-robot") + 0.3), base.z)
		var back_v: Variant = avatar.frame_of("back") if on_foot else null
		if back_v is Transform3D:
			var back_tf: Transform3D = back_v
			var bo := back_tf.origin - Vector3(0.0, avatar.lift, 0.0)
			end = Vector3(bo.x, maxf(bo.y, 0.35), bo.z)
		else:
			end = Vector3(base.x, base.y + 0.95, base.z)
		return {"hover": hover, "end": end}
	var tp: Variant = position_of(owner_unit)
	if tp is Vector3:
		var v: Vector3 = tp
		var top_h: float = top_of(owner_unit)
		var body_h: float = top_h if top_h > 0.0 else 1.4
		hover = Vector3(v.x, maxf(v.y + body_h + 0.75, DOCK_HOVER_H), v.z)
		end = Vector3(v.x, v.y + body_h * 0.6, v.z)
	return {"hover": hover, "end": end}


func _start_dock_anim(m: Mover) -> void:
	if protos == null:
		return
	var proto: ProtoDB.EntityProto = protos.entity(m.proto_id)
	if proto == null:
		return
	var cur := _drawn_now(m)
	if cur.y <= 0.01:
		cur.y = m.height
	var pts := _owner_dock_points(m.sim_follow_unit, cur)
	var hover_p := pts["hover"] as Vector3
	var end_p := pts["end"] as Vector3
	var horiz := Vector2(hover_p.x - cur.x, hover_p.z - cur.z).length()
	if horiz > DOCK_MAX_DIST:
		return
	if _docking.size() >= MAX_DOCK_ANIMS:
		var old_d: DockAnim = _docking[0]
		_free_dock_anim(old_d)
		_docking.remove_at(0)
	var d := DockAnim.new()
	d.proto_id = proto.id
	d.proto_name = proto.name
	d.owner_unit = m.sim_follow_unit
	d.start_pos = cur
	d.hover_pos = hover_p
	d.end_pos = end_p
	d.hover_dur = clampf(horiz / 5.5, 0.14, 0.32) if horiz > 0.35 else 0.12
	d.dive_dur = DOCK_DIVE_S
	var now := clock.tick if clock.tick >= 0.0 else m.sim_t0
	d.yaw = records.yaw_at(m.slot, now) if (m.slot >= 0 and m.recorded) else m.node.rotation.y
	var node := _make_node(proto)
	node.position = cur
	node.rotation.y = d.yaw
	add_child(node)
	d.node = node
	d.lift_meshes = _lift_meshes_of(node)
	d.shadow = _make_shadow(node)
	if d.shadow != null:
		d.shadow.position = Vector3(cur.x, 0.02, cur.z) + SHADOW_OFFSET
		d.shadow.rotation.y = d.yaw
		add_child(d.shadow)
	for child in node.get_children():
		var mi := child as MeshInstance3D
		if mi == null:
			continue
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if mi.has_meta("part"):
			var part_v: Variant = mi.get_meta("part")
			if part_v is ModelLibrary.AnimPart and (part_v as ModelLibrary.AnimPart).kind == "thrusters":
				d.thrusters.append(mi)
	var lift_v := Vector3(cur.x, 1.0, cur.z)
	for mi in d.lift_meshes:
		mi.set_instance_shader_parameter(&"f3d_lift_at", lift_v)
	_docking.append(d)


func _step_docking(delta: float) -> void:
	var dt := maxf(delta, 0.0)
	var nat := MoverRecords.native()
	var n := _docking.size()
	if nat != null and n > 0:
		var in_buf := PackedFloat32Array()
		in_buf.resize(n * 13)
		for idx in n:
			var d: DockAnim = _docking[idx]
			var pts := _owner_dock_points(d.owner_unit, d.end_pos)
			d.hover_pos = pts["hover"] as Vector3
			d.end_pos = pts["end"] as Vector3
			var o := idx * 13
			in_buf[o + 0] = d.elapsed
			in_buf[o + 1] = d.hover_dur
			in_buf[o + 2] = d.dive_dur
			in_buf[o + 3] = d.yaw
			in_buf[o + 4] = d.start_pos.x
			in_buf[o + 5] = d.start_pos.y
			in_buf[o + 6] = d.start_pos.z
			in_buf[o + 7] = d.hover_pos.x
			in_buf[o + 8] = d.hover_pos.y
			in_buf[o + 9] = d.hover_pos.z
			in_buf[o + 10] = d.end_pos.x
			in_buf[o + 11] = d.end_pos.y
			in_buf[o + 12] = d.end_pos.z
		var out_buf: PackedFloat32Array = nat.step_docking_batch(in_buf, dt, DOCK_ARC_LIFT, DOCK_END_SCALE)
		var i := n - 1
		while i >= 0:
			var d: DockAnim = _docking[i]
			var o := i * 8
			if out_buf[o + 0] > 0.5:
				if vehicles != null and vehicles.sprites != null:
					vehicles.sprites.emit("sparks", d.end_pos, 0.45, 0.25, Color(0.55, 0.85, 1.0, 0.9))
				_free_dock_anim(d)
				_docking.remove_at(i)
				i -= 1
				continue
			d.elapsed = out_buf[o + 1]
			var pos := Vector3(out_buf[o + 2], out_buf[o + 3], out_buf[o + 4])
			var scale_val := out_buf[o + 5]
			var thr_pitch := out_buf[o + 6]
			d.yaw = out_buf[o + 7]
			if is_instance_valid(d.node):
				d.node.position = pos
				d.node.rotation.y = d.yaw
				d.node.scale = Vector3.ONE * scale_val
				for mi in d.thrusters:
					if is_instance_valid(mi):
						var part_v: Variant = mi.get_meta("part")
						if part_v is ModelLibrary.AnimPart:
							mi.transform = VehicleAnim._pitched(part_v as ModelLibrary.AnimPart, thr_pitch)
			var lift_v := Vector3(pos.x, 1.0, pos.z)
			for mi in d.lift_meshes:
				if is_instance_valid(mi):
					mi.set_instance_shader_parameter(&"f3d_lift_at", lift_v)
			if is_instance_valid(d.shadow):
				if scale_val < 0.12:
					d.shadow.visible = false
				else:
					d.shadow.visible = true
					d.shadow.position = Vector3(pos.x, 0.02, pos.z) + SHADOW_OFFSET
					d.shadow.rotation.y = d.yaw
					d.shadow.scale = Vector3.ONE * scale_val
			i -= 1
		return
	var i := _docking.size() - 1
	while i >= 0:
		var d: DockAnim = _docking[i]
		d.elapsed += dt
		var pts := _owner_dock_points(d.owner_unit, d.end_pos)
		d.hover_pos = pts["hover"] as Vector3
		d.end_pos = pts["end"] as Vector3
		if d.elapsed >= d.hover_dur + d.dive_dur:
			if vehicles != null and vehicles.sprites != null:
				vehicles.sprites.emit("sparks", d.end_pos, 0.45, 0.25, Color(0.55, 0.85, 1.0, 0.9))
			_free_dock_anim(d)
			_docking.remove_at(i)
			i -= 1
			continue
		var pos := d.hover_pos
		var scale_val := 1.0
		var thr_pitch := 0.0
		var goal_vec := Vector2(d.hover_pos.x - d.start_pos.x, d.hover_pos.z - d.start_pos.z)
		if d.elapsed < d.hover_dur:
			var u := smoothstep(0.0, 1.0, d.elapsed / maxf(d.hover_dur, 0.001))
			pos = d.start_pos.lerp(d.hover_pos, u)
			thr_pitch = -0.22 * (1.0 - u)
		else:
			var t2 := clampf((d.elapsed - d.hover_dur) / maxf(d.dive_dur, 0.001), 0.0, 1.0)
			var u2 := t2 * t2 * (3.0 - 2.0 * t2)
			var mid := (d.hover_pos + d.end_pos) * 0.5 + Vector3(0.0, DOCK_ARC_LIFT, 0.0)
			pos = d.hover_pos.lerp(mid, u2).lerp(mid.lerp(d.end_pos, u2), u2)
			scale_val = lerpf(1.0, DOCK_END_SCALE, pow(u2, 1.4))
			thr_pitch = 0.9 * u2
			goal_vec = Vector2(d.end_pos.x - pos.x, d.end_pos.z - pos.z)
		if goal_vec.length_squared() > 1e-4:
			var goal_yaw := atan2(-goal_vec.x, -goal_vec.y)
			d.yaw = lerp_angle(d.yaw, goal_yaw, clampf(dt * 12.0, 0.0, 1.0))
		if is_instance_valid(d.node):
			d.node.position = pos
			d.node.rotation.y = d.yaw
			d.node.scale = Vector3.ONE * scale_val
			for mi in d.thrusters:
				if is_instance_valid(mi):
					var part_v: Variant = mi.get_meta("part")
					if part_v is ModelLibrary.AnimPart:
						mi.transform = VehicleAnim._pitched(part_v as ModelLibrary.AnimPart, thr_pitch)
		var lift_v := Vector3(pos.x, 1.0, pos.z)
		for mi in d.lift_meshes:
			if is_instance_valid(mi):
				mi.set_instance_shader_parameter(&"f3d_lift_at", lift_v)
		if is_instance_valid(d.shadow):
			if scale_val < 0.12:
				d.shadow.visible = false
			else:
				d.shadow.visible = true
				d.shadow.position = Vector3(pos.x, 0.02, pos.z) + SHADOW_OFFSET
				d.shadow.rotation.y = d.yaw
				d.shadow.scale = Vector3.ONE * scale_val
		i -= 1


func _update_follow_movers() -> void:
	var now := clock.tick
	if now < 0.0:
		return
	for unit in _follow_movers.keys():
		var m: Mover = _follow_movers[unit]
		if m == null or not m.sim or m.sim_state != RB_FOLLOW:
			_follow_movers.erase(unit)
			continue
		var tgt := _follow_target_pos(m)
		var base_h := Visuals.flying_height(m.type)
		var want_h := base_h
		if (m.sim_flags & RB_RETURNING) != 0 and _is_self_owner(m.sim_follow_unit) and avatar != null and avatar.vehicle == 0:
			want_h = base_h + avatar.drawn_lift()
		var h_changed := not is_equal_approx(want_h, m.height)
		var deadband := 0.04 if (m.sim_flags & RB_RETURNING) != 0 else 0.15
		if tgt == Vector2.INF or (tgt.distance_to(m.sim_end1) <= deadband and not h_changed):
			continue
		m.height = want_h
		var cur3 := _drawn_now(m)
		var cur2 := Vector2(cur3.x, cur3.z)
		m.sim_start = cur2
		m.sim_end1 = tgt
		m.sim_end2 = tgt
		m.sim_t0 = now
		var dist := cur2.distance_to(tgt)
		m.sim_t_arr1 = now + (dist / maxf(m.sim_speed, 0.001) if dist > 1e-4 else 0.0)
		m.sim_t_arr2 = m.sim_t_arr1
		m.sim_err = Vector2.ZERO
		m.sim_t_write = now
		m.target = Vector3(cur2.x, m.height, cur2.y)
		_sweep.forget_target(m.unit)
		if m.slot >= 0:
			_write_sim(m, false)
		else:
			_sync_sim_charging(m)
