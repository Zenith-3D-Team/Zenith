extends Node
## Moves the factory between chunk rebuilds, like Factorio's animations. chunk_view.gd draws
## each model's moving parts (model_library.gd, `anim_*` nodes) as their own MultiMesh and hands
## them over as Groups, with the glowing models' instances.
##
## Most of it is done by the model shader (factorio_material.gdshaderinc, anim_mode) from each
## instance's state in its custom data, which this writes only when that state changes, never
## per frame:
##
## - spinning parts (drill heads, assembler arms, steam engine flywheels) turn while the mod
##   reports the machine working (`st`, world.working), spinning up and coasting to a stop;
## - glowing surfaces (furnace fire, `anim_glow_*` parts) fade in and out with the working
##   state (activity_glow); an inserter's (a modeller's burner inserter's lit burner) with its hand's
##   motion instead (ARM_STATE_TYPES, arm_moving);
## - cycling parts (ModelLibrary.CYCLES: pistons, crusher jaws) slide or swing once per loop of
##   Factorio's animation while the machine works;
## - rocking parts (the pumpjack's beam) see-saw with their model's crank;
## - pistons (`bob_*`) go up and down in their windows while a pump works, and the power switch's
##   core (`switch`) slides in while it's on;
## - lights (`lit_*` parts) show, lit, while the entity's reported state is one of LIT_STATES:
##   rail and chain signals' lamps by colour, accumulators' glow while charging or discharging,
##   lightning rods and collectors when a strike lands on them (`lt`, strike());
## - hatches (ModelLibrary.HATCHES: the rocket silo's doors, cargo hatches) slide open while a
##   rocket or cargo pod is at the entity (movers.gd), a client-side guess; roboport hatch doors
##   (`door_n`, `door_s`) open while a robot lands or starts and its charging points (`charge`)
##   light up while one charges, and a logistic chest's hatch (`hatch_e`, `hatch_w`) opens while
##   one takes or brings something (from the robots' flights, `rb`); gate doors sink into the ground
##   as the bridge says Factorio opens and closes them (`st`), else (no state sent) while the
##   character or a friendly vehicle is close (Factorio opens them for its own force).
##   Those near the camera are looked for here a few times a second; the shader moves them.
##
## What needs the game's state every frame stays here, in the chunks near the camera:
##
## - turret heads turn, raise, fold and fire as the mod's turret states say (turrets.gd);
## - the asteroid collector's arm (`reach_collector_*`) reaches for asteroid chunks, catches them
##   and pulls them in (collectors.gd);
## - worms attack what the mod says they shoot at (`en`, through creatures.gd), turned its way,
##   and are up while the mod says anything they would attack is within their prepare range
##   (`mst`); not told (an older mod, --worm-rise=old), while the character is, and a while after an
##   attack. With a mod without `en`, they attack the character within their range.
##
## `still` parts are only separate so they can stay upright (model_library.gd, UPRIGHT_PREFIX) and
## don't move. Belts move in the shader alone (belt_speed), and inserter arms in inserter_arms.gd.
##
## The shader's clock (f3d_anim_time) is this node's time since the start of its latest even and
## odd EPOCH, so it stays small and precise in a long game; each new epoch every state is moved
## onto it, a few groups a frame, before the older clock starts again.

## A rocket silo's `st`: the doors open from the first (rockets.gd), and the second shuts them.
const SILO_OPENING := 2
const SILO_RISING := 3
const SILO_UP := 4
const SILO_CLOSING := 5
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Switches := preload("res://scripts/switches.gd")
const FactorioMotion := preload("res://scripts/world/factorio_motion.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const WagonDoors := preload("res://scripts/world/wagon_doors.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const RecordScan := preload("res://scripts/world/record_scan.gd")

## Entity types the mod reports working states for (ANIMATED_TYPES in the mod's registry.lua).
## Others (turrets, chests) count as always working for their glow.
const STATE_TYPES := {
	"assembling-machine": true, "furnace": true, "mining-drill": true, "lab": true, "boiler": true,
	"generator": true, "reactor": true, "radar": true, "rocket-silo": true, "pump": true,
	"offshore-pump": true, "beacon": true, "burner-generator": true, "fusion-reactor": true,
	"fusion-generator": true, "agricultural-tower": true, "asteroid-collector": true, "lamp": true,
	"thruster": true, "rail-signal": true, "rail-chain-signal": true, "accumulator": true,
	"power-switch": true, "splitter": true, "lane-splitter": true,
}
## Entity types whose glow follows their hand rather than `st` (the bridge sends none for inserters): lit
## while inserter_arms.gd draws the hand moving (arm_moving), dark while it waits and where no live arm is
## drawn (past the bridge's hands radius the arm rests). A burner inserter burns fuel only as its hand moves
## (Factorio's energy_per_movement and energy_per_rotation, no drain; its burner's light_flicker is black and
## its sprite has no fire), so a modeller's lit burner (Vasillo's burner-inserter.glb) burns only then (L4).
## --inserter-glow=always: lit all the time, as before.
const ARM_STATE_TYPES := {"inserter": true}
static var arm_glow := true
## Entity types whose glow follows their temperature (the bridge's `ht`, fluids_power.gd heat): none up to
## Factorio's minimum_glow_temperature, whole at its max_temperature, in between by degree, as Factorio lays its
## heated pictures on (measured on heat pipes at 500, 700 and 1000 °C, by day: 0.23, 0.52 and 1 of the whole; the
## degrees give 0.23, 0.54 and 1), in eighths. The bridge says temperatures near the character only (its detail
## radius): beyond it each keeps the last one heard, and one never heard is dark, unless it works on heat (a heat
## exchanger, a burning reactor: HEAT_UNHEARD). FUE5's heat pipes glow by their copper's emission. A heat exchanger's
## glow (HEAT_EXTRA_TYPES: a boiler the bridge sends a temperature for) follows its heat too, not its working state.
## --heat-glow=onoff: heat pipes lit whole from the minimum, exchangers while they work, as before.
## --heat-glow=always: heat pipes lit all the time, as any glowing model without a state.
const HEAT_STATE_TYPES := {"heat-pipe": true}
const HEAT_EXTRA_TYPES := {"boiler": true}
## Most prototypes' minimum_glow_temperature and max_temperature (Factorio 2.1.24; the bridge says which differ).
const HEAT_RANGE := Vector2(350.0, 1000.0)
## What a machine that works on heat, or makes it, is taken to have until its temperature is heard: the least a heat
## exchanger works at (its min_working_temperature).
const HEAT_UNHEARD := 500.0
## Factorio's boiler run on heat; a mod's is known from its first temperature on.
const HEAT_BOILER := "heat-exchanger"
## anim_native.h HEAT_GUESS_BASE and HEAT_STEPS.
const HEAT_GUESS_BASE := 32
const HEAT_STEPS := 8.0
static var heat_glow := true
## Godot's OpenGL renderer keeps an instance's custom data as half floats: whole numbers to 2048 only, a fraction beside them
## to 1/64 at best from 16 on. The flags of a timed instance (anim_native.h) then lose their lowest bits under the heat's
## eighths (from 4096) and a machine's own speed (16 to 4080). So there heat glows whole or not at all, as with
## --heat-glow=onoff, and machines turn at their models' own speed, as with --machine-state=old.
static var half_data := RenderingServer.get_current_rendering_method() == "gl_compatibility"
static var heat_whole := half_data  # (after half_data: they are worked out in this order)
## Entity types whose glow is their activity light: lit while they have power (the bridge's `pw`, fluids_power.gd
## unpowered), dark without. --combinator-display=off: lit all the time.
const POWER_STATE_TYPES := {"arithmetic-combinator": true, "decider-combinator": true, "selector-combinator": true}
static var power_glow := Switches.on("--combinator-display")
## `st`'s state for a belt or loader switched off by the circuit network (the mod's belt_switch.lua).
## What can be switched off, and an instance's custom data while its surface stands still (the model
## shader's BELT_OFF; a glowing model's instances say so with flag 8 of their timed data).
const SWITCHED_OFF := 5
const SWITCHABLE_TYPES := {"transport-belt": true, "loader": true, "loader-1x1": true}
const BELT_STOPPED := Color(0.0, 0.0, 5.0, 0.0)
## Chunks whose nearest edge is within this many tiles of the camera's focus have their turrets,
## collectors, worms, hatches, doors and gates looked after.
const RADIUS := 40.0
## Turrets are looked after further out, as a fight is seen from well past RADIUS.
const TURRET_RADIUS := 96.0
## Parts of an asteroid collector's arm (collectors.gd moves them).
const COLLECTOR_PREFIX := "reach_collector_"
## Full speed by part kind, turns per second, close to Factorio's animation loops (an electric
## mining drill's 30 frames at 0.4 take 1.25 s; an assembler's 64 frames about a second; a steam
## engine's 32 frames about half a second).
const SPIN_SPEEDS := {"spin_drill": 0.45, "spin_arms": 0.3, "spin_flywheel": 1.6, "spin_flywheel_ns": 1.6, "spin_crank": 0.75, "spin_radar": 0.6}
## Rocking parts (`rock_*`, the pumpjack's walking beam) follow the model's crank: this many
## radians either way, in step with ROCK_DRIVER's turn.
const ROCK_AMPLITUDE := 0.2
const ROCK_DRIVER := "spin_crank"
## The agricultural tower's crane swings slowly round while the tower works (m-space2); a
## splitter's gear wheels turn about once per two loops of its 32-frame structure (a guess at the
## gears' turn from the sprite, at yellow speed).
const SPIN_SPEEDS_EXTRA := {"spin_crane": 0.04, "spin_turbine_pad": 0.09, "spin_turbine_fan": 0.23, "spin_gear": 60.0 / 64.0, "engine_fan": 2.2}
## Models whose parts move whether or not the mod reports them working (Factorio runs their
## animation all the time): the landing pad's turbine.
const ALWAYS_MOVING := {"cargo-landing-pad": true}
## Overrides by model name.
const MODEL_SPEEDS := {"burner-mining-drill": 0.9, "burner-mining-drill-east": 0.9, "burner-mining-drill-south": 0.9,
	"burner-mining-drill-west": 0.9}
## Parts that move whenever the entity is drawn: a fish's tail. (A splitter's gear wheels, cranks
## and rack move while items pass through it, from the mod's `st`.)
const ALWAYS_ON := {"tail_fish": true}
const DEFAULT_SPIN := 0.5
## Tiles a second a wheel rolls at in the Model packs preview (a train pulling away).
const PREVIEW_ROLL_SPEED := 3.0
## Seconds to get about two thirds of the way to full speed, or to a stop (the shader's ANIM_*).
const SPIN_UP := 0.35
const SPIN_DOWN := 0.9
const GLOW_UP := 0.25
const GLOW_DOWN := 0.9
const TURRET_LOOK := 0.15  # seconds between looking for a robot near a roboport
const CLEANUP_INTERVAL := 5.0
## The cleanup's script time a frame: a pass over the states of entities gone walks this long a frame
## until it has seen them all (`--anim-sweep=old`: all of them in one frame, as before; with tens of
## thousands of states that was a 4-6 ms frame every five seconds).
const SWEEP_USEC := 200
## Roboports: doors open (slide this many tiles) while a robot is this close; how fast they move.
const DOOR_TRAVEL := 0.5
const DOOR_SPEED := 1.2
const ROBOT_NEAR := 3.0
const ROBOPORT_KINDS := {"door_n": true, "door_s": true, "charge": true, "hatch_e": true, "hatch_w": true}
## How far each door kind opens ("angle" units of its slide, model_library.gd SLIDE_KINDS).
const DOOR_OPEN := {"door_n": DOOR_TRAVEL, "door_s": DOOR_TRAVEL, "hatch_e": 1.0, "hatch_w": 1.0}
## A logistic chest's hatch opens for a robot this close; Factorio's robot_door is 7 frames, so
## it snaps open.
const HATCH_NEAR := 1.2
## How near its middle a robot's flight begins or ends at a roboport (its hatch; its charging points are 1.6 out
## and more) or a chest, to be for it (movers.gd robot_at_work). --robot-doors=near: any robot within reach opens
## the doors and lights the charging points, also one flying past, as before.
const ROBOPORT_OWN := 1.0
const HATCH_OWN := 0.6
static var robot_doors_near := Switches.has("--robot-doors=near")
const HATCH_SPEED := 6.0
## Roboport charging points light up and go out at this much a second.
const CHARGE_SPEED := 4.0
## Lit parts: the reported states (`st`) that show them. Signals: 1 green, 2 yellow, 3 red, 4 blue;
## accumulators: 1 charging, 2 discharging. `lit_strike` lights from strikes instead.
const LIT_STATES := {"lit_green": [1], "lit_yellow": [2], "lit_red": [3], "lit_blue": [4],
	"lit_charge": [1], "lit_discharge": [2], "lit_strike": []}
## Lit parts that flicker, like Factorio's arcs on accumulators and lightning attractors.
const FLICKER := {"lit_charge": true, "lit_discharge": true, "lit_strike": true}
## A lightning attractor's glow after a strike: up over its charge animation (24 frames), then
## fading as it discharges, seconds (the shader's ANIM_STRIKE_*).
const STRIKE_RISE := 0.4
const STRIKE_FADE := 2.5
const STRIKE_REACH := 1.5  # tiles between a strike's point and the attractor it lights
const STRIKE_GONE := 4.0  # seconds after which a strike's glow is under the shader's 0.02
## Pistons (`bob_*`) while working, cycles a second: a pump's 32 frames at 0.5, an offshore
## pump's at 0.25. `bob_b` runs half a cycle behind `bob_a`.
const BOB_SPEEDS := {"pump": 60.0 / 64.0, "offshore-pump": 60.0 / 128.0, "offshore-pump-east": 60.0 / 128.0,
	"offshore-pump-south": 60.0 / 128.0, "offshore-pump-west": 60.0 / 128.0}
const BOB_PHASE := {"bob_a": 0.0, "bob_b": PI}
## The power switch's core slides in over its power_on_animation: 6 frames at 0.2, half a second.
const SWITCH_SPEED := 2.0
## Worms (Factorio's enemy-constants.lua), by size: [range, range + prepare_range] in tiles.
## The family's model is scaled per tier, so its height tells the tier.
const WORM_RANGES := [[0.75, 25.0, 33.0], [0.9, 30.0, 46.0], [1.1, 38.0, 62.0], [9.0, 48.0, 84.0]]
## Seconds each change of state takes: 1 / speed ticks (the speeds are progress per tick):
## preparing 0.024, folding 0.015, starting attack 0.034, ending attack 0.016.
const WORM_RISE := 1.0 / 0.024 / 60.0
const WORM_FOLD := 1.0 / 0.015 / 60.0
const WORM_START_ATTACK := 1.0 / 0.034 / 60.0
const WORM_END_ATTACK := 1.0 / 0.016 / 60.0
## Seconds a worm stays prepared after its last attack before folding (its target is still in
## its prepare range as far as anyone can tell).
const WORM_HOLD := 6.0
const WORM_TURN := 8.0  # radians a second (Factorio's worms turn almost at once)
## Gates: Factorio's opening_speed (0.0667 a tick, a quarter second), and how close something
## must be to open one (tiles from the gate's centre).
const GATE_SPEED := 0.0666666 * 60.0
const GATE_REACH := 2.5
## Factorio's gate prototypes have activation_distance 3, but the client isn't sent it: 4 kept.
const GATE_VEHICLE_REACH := 4.0
## `--gate-open=old`: the old rule, the world's focus (where an add-on's camera looks) opening gates
## within GATE_REACH and flying robots opening them like vehicles.
static var gate_old := Switches.has("--gate-open=old")
## A gate's real state, from the bridge (`st`, its perf switch gate_state): 0 closed, 1 opening, 2 opened,
## 3 closing. A gate with one follows it and isn't guessed for; one without (an old bridge, the switch off, the
## mock) is guessed as before. `--gate-state=guess`: every gate guessed whatever is sent, with the fixed vehicle
## reach (the behaviour before the bridge sent gates).
static var gate_guess := Switches.has("--gate-state=guess")
const GATE_CLOSED := 0
const GATE_OPENING := 1
const GATE_OPENED := 2
const GATE_CLOSING := 3
## The guess: a vehicle's reach grows to GATE_LEAD seconds of its travel (at least GATE_VEHICLE_REACH), so the
## doors are down when a fast one arrives (they take a quarter second).
const GATE_LEAD := 0.4

## How the shader moves a part (factorio_material.gdshaderinc anim_mode). NONE: turned here
## (turret heads, collectors' arms) or not at all.
const MOTION_NONE := 0
const MOTION_SPIN := 1
const MOTION_CYCLE := 2
const MOTION_ROCK := 3
const MOTION_BOB := 4
const MOTION_LIT := 5
const MOTION_LINEAR := 6
const MOTION_FADE := 7
## A modeller's baked (skeletal) animation, played from its bones' texture (model_skin.gd).
const MOTION_BAKED := 8
const MOTION_BAKED_LINEAR := 9
const WAVES := {"out": 0, "swing": 1, "spin": 2}
## What this node does with a Group (Group.kind).
const KIND_GLOW := 0  # a glowing model's instances: written when the working state changes
const KIND_WORM := 1  # turned and raised here every frame
const KIND_TURRET := 2  # turrets.gd, every frame
const KIND_COLLECTOR := 3  # collectors.gd, every frame
const KIND_STILL := 4  # never moves
const KIND_TIMED := 5  # spinning, cycling, rocking, pistons: written when the working state changes
const KIND_LIT := 6  # written when the state changes or lightning strikes
const KIND_SWITCH := 7  # written when the state changes
const KIND_HATCH := 8  # looked for pods and rockets near, written when that changes
const KIND_ROBOPORT := 9  # looked for robots near
const KIND_GATE := 10  # looked for the character and vehicles near
## Loaded with this script, so shader_warmup.gd warms it with the world's shaders.
const MachineReactiveShader := preload("res://shaders/machine_reactive.gdshader")
## world.prof keys for the script time each kind of group takes a frame (--stutter-probe shows them as w_<key>).
const PROF_KEYS := {KIND_WORM: "anim_worms", KIND_TURRET: "anim_turrets", KIND_COLLECTOR: "anim_collectors",
	KIND_HATCH: "anim_near", KIND_ROBOPORT: "anim_near", KIND_GATE: "anim_near"}
## Seconds of each of the shader's two clocks before it starts again (f3d_anim_time). Float
## precision over twice this is about 0.25 ms.
const EPOCH := 1800.0
## Microseconds a frame spent moving states onto a new epoch's clock.
const MIGRATE_USEC := 300


## One MultiMesh this animates: a moving part's instances (`part`), or a glowing model's
## static instances (part null). Index i is the i-th entity in every array.
class Group:
	var mm: MultiMesh
	var part: ModelLibrary.AnimPart
	var keys: Array = []
	var units := PackedInt64Array()
	var bases: Array[Transform3D] = []
	var stateful := PackedByteArray()  # state_source per instance: 1 the entity reports a working state, 2 its hand says
	var hint_sg := PackedByteArray()  # snapshot `extra.sg` fallback per instance (1-4) for distant rail signals
	## Each instance's custom data as last set, so nothing reads it back from the RenderingServer
	## (a wait for the render thread when it runs on its own).
	var customs := PackedColorArray()
	var kind := -1  # KIND_*
	var woundable := false  # true for worms (rig_mode == 4) and spawners (rig_mode == 2)
	var epoch := -1  # the clock epoch all its instances were last written on
	var _look_host: Object = null
	var _look_cx := 0
	var _look_cy := 0
	var _look_slot := -1
	var look := 0.0:  # near-checked groups: seconds to the next look (each group on its own beat)
		set(v):
			look = v
			if _look_host != null and _look_slot >= 0:
				_look_host.call(&"_sync_group_look", _look_cx, _look_cy, _look_slot, v)
	var clip_colors: Array[Color] = []  # shared with the native batch, avoids render-thread readback
	var drawn: Array[Transform3D] = []  # turret heads, collectors' arms: each instance's transform as last set
	var arms: RefCounted  # collectors' arms: what collectors.gd keeps of this group (CollectorPartsNative)
	var _index := {}  # entity key -> instance index, or an Array of them (indices_of)
	var _buf := PackedFloat32Array()
	var _stride := 0
	var _custom_off := 0
	## --anim-write-hoist: _write's per-part answers (always moving, splitter roller, scattered start), worked
	## out once for the group, not for each instance each write (part is fixed for a group's life).
	var _part_known := false
	var _p_always := false
	var _p_roller := false
	var _p_scatter := false
	var _p_lit_mask := 0
	## Resolved at placement so proximity checks don't look up the pack.
	var silo_door := false
	var reach := 0.0
	var types: Array = []  # native movers.pick type filter
	var state_key := ""

	## The instances of an entity in this group (cargo bays' pieces put one entity in several).
	func indices_of(key) -> Array:
		if _index.is_empty() and not keys.is_empty():
			for i in keys.size():
				var k = keys[i]
				var prev = _index.get(k)
				if prev == null:
					_index[k] = i
				elif prev is Array:
					prev.append(i)
				else:
					_index[k] = [prev, i]
		var found = _index.get(key)
		if found == null:
			return []
		return found if found is Array else [found]


## An entity's state. Its parts' motion and its glow: what they ease towards (`on`, `glowing`),
## and where they were when that last changed (`at`), which the shader works on from.
class State:
	var _key: Variant = null
	var started := false  # the motion and glow below are set
	var always := false  # parts that move whether or not it works (ALWAYS_ON, ALWAYS_MOVING)
	var rollers: State  # a splitter's rollers: its belts always run, its gears only as items pass
	var stateful := true
	var on := false
	var glowing := false
	var at := 0.0  # the animator's time of the last change
	var speed := 0.0  # 0 (still) to 1 (full speed), then
	var dist := 0.0  # seconds at full speed it had moved by then (each part's loops: rate * dist)
	var glow := 0.0  # 0 to 1, then
	var lin := {}  # linear part kind -> [at, amount then, open]
	var strike_at := -1e9  # lit_strike parts: when the last strike landed
	var target = null  # whether a robot (a gate: a friendly vehicle or robot) was near at the last look
	var looked := -1e9  # when that was: a roboport's three parts and a chest's two hatch halves share it
	var activity := -1.0  # a worm: folded 0, prepared 1, attacking 2; -1 until drawn
	var idle_timer := 0.0  # a worm: seconds it stays prepared after its last attack (WORM_HOLD)
	var yaw := 0.0  # a worm's turn towards its target

	func speed_at(t: float) -> float:
		var goal := 1.0 if on else 0.0
		return goal + (speed - goal) * exp(-(t - at) / (SPIN_UP if on else SPIN_DOWN))

	func dist_at(t: float) -> float:
		var goal := 1.0 if on else 0.0
		var tau := SPIN_UP if on else SPIN_DOWN
		return dist + goal * (t - at) + (speed - goal) * tau * (1.0 - exp(-(t - at) / tau))

	func glow_at(t: float) -> float:
		var goal := 1.0 if glowing else 0.0
		return goal + (glow - goal) * exp(-(t - at) / (GLOW_UP if glowing else GLOW_DOWN))

	## The same motion and glow from `t` on, aiming at `on_now` and `glowing_now` from then.
	func change(t: float, on_now: bool, glowing_now: bool) -> void:
		dist = dist_at(t)
		speed = speed_at(t)
		glow = glow_at(t)
		at = t
		on = on_now
		glowing = glowing_now

	## Whether it has never moved: its parts are at rest as modelled (no loop phase yet).
	func at_rest() -> bool:
		return dist == 0.0 and speed == 0.0 and not on


## The world mirror (world.gd): chunks, entities, working states and the focus.
var world: Node
## movers.gd, for roboports and gates; found as the world's sibling "Movers" when not set.
var movers: Node
## machine_reactive.gd: working machines' parts in FSR 2.2's reactive mask, made at the first frame.
var machine_mask: RefCounted
## turrets.gd: turret heads turn, raise and fire from the mod's turret states (main.gd sets it).
var turrets: Node
## collectors.gd: asteroid collectors' arms (main.gd sets it).
var collectors: Node
## rockets.gd: a launch holds its silo's doors open.
var rockets: Node
## Where the client's own character stands (tiles, ground plane), or Vector2.INF when it has none
## here (not connected, the remote view on another surface). main.gd sets it every frame: gates open
## for it, not for the focus, which an add-on's camera moves to wherever it looks.
var character_at := Vector2.INF
## Instances' states written (place, state changes, migration) and the microseconds that took,
## for probes and tests.
var writes := 0
var write_usec := 0
## Counts the working states the mod reported (state_changed), so signal_lights.gd can tell whether
## any changed since it last looked.
var state_serial := 0

var _states := {}  # entity key -> State
## Every key in _states, in the order they came (only the cleanup and reset take keys out of _states, so
## each is here once): the spread cleanup walks it from _sweep_at with no copy of the keys.
var _state_keys: Array = []
## The spread cleanup's pass: -1 between passes, else the next index into _state_keys; then the
## wound tables' keys as they were when it reached them (small: worms and spawners loaded).
var _sweep_at := -1
var _sweep_wounds: Array = []
var _sweep_wound_groups: Array = []
var _sweep_stage := 0
## `--anim-sweep=old`: the whole cleanup in one frame every CLEANUP_INTERVAL.
## --anim-tick-groups=on (the default) | off: _process walks each chunk's anim_tick_groups (the kinds it ticks) instead of
## every group of anim_groups and skipping the rest.
static var tick_groups := not Switches.has("--anim-tick-groups=off")
static var sweep_old := Switches.value("--anim-sweep") == "old"
## Main-thread trim step 2 (`--native-main-trim=on|off`, default on): C++ chunk grid sweep & look-timer
## gating in AnimNative. Off restores the legacy GDScript chunk grid loop.
static var native_main_trim := Switches.on("--native-main-trim")
var _tick_reg_chunks := {}  # Vector2i -> true: chunks registered with AnimNative
var _tick_reg_active := false
## _write's per-part answers kept on the group (Group._p_*), night-perf iteration 3: a new chunk's group
## asked them for every instance (string searches on the model's name); `--anim-write-hoist=off` = before.
static var write_hoist := Switches.on("--anim-write-hoist")
var _time := 0.0
var _epoch := 0
var _migrate: Array = []  # chunk coords whose groups still need moving onto the current clock
var _cleanup_timer := 0.0
## --worm-rise=old: worms rise for the character only, whatever the mod says.
static var worm_rise := Switches.value("--worm-rise", "on") != "old"
## --worm-state=<0|1|2>: every worm folded, prepared or attacking (for looking at them).
var _worm_override := -1.0
## (ARM_STATE_TYPES) The inserters whose hand inserter_arms.gd draws moving now (unit -> 1), and those
## a glowing group holds (unit -> true): only theirs are written again when a hand starts or stops.
var arm_working := {}
var _arm_units := {}
## (HEAT_STATE_TYPES) What glows by its heat: unit -> 16 + eighths of the glow (anim_native.h HEAT_STEP_BASE), or 1
## lit whole. Also in it: the units of _power_units that have power (1).
var heat_working := {}
## The last temperature heard of each unit, °C.
var heat_temps := {}
var _heat_prune_at := 4096  # with so many, the entities gone since are forgotten
var _heat_ranges := {}  # prototype id -> its own range (`ht`'s hr)
var heat_serial := 0  # raised with every new range
var _heat_kinds := {}  # unit -> [its range, 1 for a boiler], ZERO when its glow isn't its heat (anim_heat_levels)
## The units without power or not connected (unit -> true), as the last complete `pw` says; dark_changed has those
## that went dark or lit up. (POWER_STATE_TYPES) _power_units: those a glowing group holds.
signal dark_changed(units: Array)
var dark := {}
var _power_units := {}
var _unit_sweep: Array = []  # the units of _arm_units and _power_units still to be looked for in the world (_forget_units)
## Live blood & bullet wounds on static creatures (worms rig_mode == 4, spawners rig_mode == 2):
## unit -> packed negative INSTANCE_CUSTOM.b, and unit -> Array of [WeakRef(Group), instance_idx].
var _wounds := {}
var _wound_groups := {}
var _nat: RefCounted = null

## Group.stateful: the entity's glow and parts follow `st` (world.working), or its hand (arm_working).
const STATE_REPORTED := 1
const STATE_ARM := 2
const STATE_HEAT := 3
const STATE_POWER := 4


func _init() -> void:
	_ensure_native()


func _ensure_native() -> RefCounted:
	if _nat == null and NativeLibrary.ensure() and ClassDB.class_exists(&"AnimNative"):
		_nat = ClassDB.instantiate(&"AnimNative")
	return _nat


func _ready() -> void:
	for arg in Switches.args():
		if arg.begins_with("--worm-state="):
			_worm_override = float(arg.get_slice("=", 1))
		elif arg.begins_with("--inserter-glow="):
			arm_glow = arg.get_slice("=", 1) != "always"
		elif arg.begins_with("--heat-glow="):
			heat_glow = arg.get_slice("=", 1) != "always"
			heat_whole = half_data or arg.get_slice("=", 1) == "onoff"
	_update_clock()


static func has_state(proto_type: String) -> bool:
	return STATE_TYPES.has(proto_type)


## Where an entity type's glow and moving parts take their state from (Group.stateful): 0 none (always
## working), STATE_REPORTED the bridge's `st`, STATE_ARM its hand (ARM_STATE_TYPES).
static func state_source(proto_type: String) -> int:
	if STATE_TYPES.has(proto_type):
		return STATE_REPORTED
	if arm_glow and ARM_STATE_TYPES.has(proto_type):
		return STATE_ARM
	if heat_glow and HEAT_STATE_TYPES.has(proto_type):
		return STATE_HEAT
	if power_glow and POWER_STATE_TYPES.has(proto_type) and RecordScan.ready():
		return STATE_POWER
	return 0


## inserter_arms.gd: an inserter's drawn hand started or stopped moving (L4). Its glow eases on or off
## from now; one whose model doesn't glow is only noted (a group made later reads it).
func arm_moving(rec, moving: bool) -> void:
	if rec == null:
		return
	var unit := int(rec.unit)
	if moving == arm_working.has(unit):
		return
	if moving:
		arm_working[unit] = 1
		SoundNotes.inserter(rec)
	else:
		arm_working.erase(unit)
	if _arm_units.has(unit):
		state_changed(rec)


## fluids_power.gd: temperatures came (unit -> °C, all in range or those of the parts that arrived). Units whose glow
## moved to another eighth ease there from now; nothing else is written again.
func heat_changed(temperatures: Dictionary) -> void:
	var nat := _ensure_native()
	var old := NativeLibrary.is_old(nat, &"anim_heat_levels", "what heat makes glow is lit whole, as with --heat-glow=onoff")
	heat_whole = heat_whole or old
	if heat_whole:
		heat_temps = temperatures
	else:
		heat_temps.merge(temperatures, true)
		if heat_temps.size() > _heat_prune_at and world != null:
			_prune_heat()
	if old:
		_lit_whole(temperatures)
		return
	var before := heat_working
	if heat_whole and not _power_units.is_empty():
		before = heat_working.duplicate()  # (without the powered ones, none of heat's: each `ht` had them written again)
		for unit in _power_units:
			before.erase(unit)
	var levels: Array = nat.anim_heat_levels(temperatures, _heat_kinds, before, heat_whole)
	var known := false
	for unit in levels[2] as PackedInt64Array:
		var kind: Variant = _heat_kind(unit)
		if kind != null:
			_heat_kinds[unit] = kind
			known = true
	if known:
		levels = nat.anim_heat_levels(temperatures, _heat_kinds, before, heat_whole)
	heat_working = levels[0]
	if heat_whole:  # (made anew: the powered ones are none of heat's)
		for unit in _power_units:
			if not dark.has(unit):
				heat_working[unit] = 1
	_write_units(levels[1])


## What anim_heat_levels does with `whole`, for a library without it.
func _lit_whole(temperatures: Dictionary) -> void:
	var now := {}
	var changed := PackedInt64Array()
	for unit in temperatures:
		var kind: Variant = _heat_kind(int(unit))
		if kind is Vector3 and (kind as Vector3).y > (kind as Vector3).x and float(temperatures[unit]) >= (kind as Vector3).x:
			now[int(unit)] = 1
			if int(heat_working.get(int(unit), 0)) != 1:
				changed.append(int(unit))
	for unit in _power_units:
		if not dark.has(unit):
			now[unit] = 1
	for unit in heat_working:
		if not now.has(unit):
			changed.append(int(unit))
	heat_working = now
	_write_units(changed)


## Forgets the temperatures of entities that are gone.
func _prune_heat() -> void:
	for table: Dictionary in [heat_temps, heat_working, _heat_kinds]:
		for unit in table.keys():
			if not world.entities.has(unit):
				table.erase(unit)
	_heat_prune_at = maxi(4096, 2 * heat_temps.size())


## [minimum glow temperature, maximum, 1 for a boiler] of a unit whose glow is its heat, zero of any other (a reactor's
## glowing part is its working light), null while its record hasn't come.
func _heat_kind(unit: int) -> Variant:
	var rec = world.entities.get(unit) if world != null else null
	if rec == null:
		return null
	var proto = world.protos.entity(int(rec.proto_id)) if world.get("protos") != null else null
	if proto == null:
		return Vector3(HEAT_RANGE.x, HEAT_RANGE.y, 0.0)
	var boiler: bool = HEAT_EXTRA_TYPES.has(proto.type) and not heat_whole
	if boiler or HEAT_STATE_TYPES.has(proto.type):
		var span := heat_range(int(rec.proto_id))
		return Vector3(span.x, span.y, 1.0 if boiler else 0.0)
	return Vector3.ZERO


func _is_heat_boiler(unit: int) -> bool:
	var rec = world.entities.get(unit) if world != null else null
	var proto = world.protos.entity(int(rec.proto_id)) if rec != null and world.get("protos") != null else null
	return proto != null and proto.name == HEAT_BOILER


## `ht`'s hr: a prototype whose glow goes from another temperature to another.
func set_heat_range(proto_id: int, span: Vector2) -> void:
	if heat_range(proto_id) != span:
		_heat_ranges[proto_id] = span
		heat_serial += 1
		_heat_kinds.clear()


func heat_range(proto_id: int) -> Vector2:
	return _heat_ranges.get(proto_id, HEAT_RANGE)


## How far a temperature is between the first glow and the whole one, 0 to 1.
static func heat_part(span: Vector2, temperature: float) -> float:
	return clampf((temperature - span.x) / maxf(span.y - span.x, 1.0), 0.0, 1.0)


## glow_layers.gd: whether machines show their heated pictures. Not with --heat-glow=onoff or =always (before there were
## none).
static func heat_shown() -> bool:
	return heat_glow and not heat_whole


## The glow of many units written again at once: each group of their chunks in one call.
func _write_units(units: PackedInt64Array) -> void:
	if world == null or units.is_empty():
		return
	var by_chunk := {}
	for unit in units:
		var rec = world.entities.get(unit)
		if rec != null:
			if not by_chunk.has(rec.chunk):
				by_chunk[rec.chunk] = []
			(by_chunk[rec.chunk] as Array).append(rec.key)
	var working: Dictionary = world.working
	for c in by_chunk:
		var cv = world.chunks.get(c)
		if cv == null:
			continue
		for group: Group in cv.anim_groups:
			if group.kind != KIND_GLOW and group.kind != KIND_TIMED:
				continue
			var idxs := PackedInt32Array()
			for key in by_chunk[c]:
				idxs.append_array(PackedInt32Array(group.indices_of(key)))
			_write_indices_native(group, idxs, working)


## fluids_power.gd: a complete `pw` came (unit -> 0 no power, 1 low power, 2 not connected).
func power_changed(states: Dictionary) -> void:
	var now := {}
	for unit in states:
		if int(states[unit]) != 1:
			now[int(unit)] = true
	var changed: Array = []
	for unit in dark:
		if not now.has(unit):
			changed.append(unit)
	for unit in now:
		if not dark.has(unit):
			changed.append(unit)
	if changed.is_empty():
		return
	dark = now
	for unit in changed:
		if _power_units.has(unit):
			_note_power(unit)
			if world != null:
				state_changed(world.entities.get(unit))
	dark_changed.emit(changed)


func _note_power(unit: int) -> void:
	_power_units[unit] = true
	if dark.has(unit):
		heat_working.erase(unit)
	else:
		heat_working[unit] = 1


## A moving part's or glowing model's custom data as the parts this node turns read it: the
## entity's position (x, z), its direction (0-3: north, east, south, west) and how much it glows.
static func custom_for(rec, level: float) -> Color:
	return Color(rec.pos.x, rec.pos.y, float(posmod(int(round(rec.dir / 4.0)), 4)), level)


func reset() -> void:
	_states.clear()
	_state_keys.clear()
	_sweep_at = -1
	_sweep_wounds.clear()
	_sweep_wound_groups.clear()
	_unit_sweep.clear()
	_migrate.clear()
	arm_working.clear()
	_arm_units.clear()
	heat_working.clear()
	heat_temps = {}
	_heat_prune_at = 4096
	_heat_ranges.clear()
	heat_serial += 1
	_heat_kinds.clear()
	dark.clear()
	_power_units.clear()
	_wounds.clear()
	_wound_groups.clear()
	_tick_reg_chunks.clear()
	_tick_reg_active = false
	if _ensure_native() != null:
		_nat.anim_reset()


func _sync_group_look(cx: int, cy: int, slot: int, v: float) -> void:
	if _nat != null:
		_nat.anim_tick_set_group_look(cx, cy, slot, v)


func register_chunk(cv: Object) -> void:
	if cv == null:
		return
	var nat := _ensure_native()
	if nat == null:
		return
	var c: Vector2i = cv.coord
	_tick_reg_chunks[c] = true
	_tick_reg_active = true
	var groups: Array = cv.anim_tick_groups
	var slots: PackedInt32Array = nat.anim_tick_set_chunk(c.x, c.y, groups)
	var ns := slots.size()
	for i in groups.size():
		var g: Group = groups[i]
		if g == null:
			continue
		var slot := slots[i] if i < ns else -1
		if slot >= 0:
			g._look_host = self
			g._look_cx = c.x
			g._look_cy = c.y
			g._look_slot = slot
		else:
			g._look_host = null
			g._look_slot = -1


func erase_chunk(c: Vector2i) -> void:
	_tick_reg_chunks.erase(c)
	if _nat != null:
		_nat.anim_tick_erase_chunk(c.x, c.y)


func clear_chunks() -> void:
	_tick_reg_chunks.clear()
	_tick_reg_active = false
	if _nat != null:
		_nat.anim_tick_clear_chunks()


## Sets live bloodiness (0..1) and bullet-hit count (0..8) on a living static creature `unit`
## (worm rig_mode == 4 or spawner rig_mode == 2), packed into negative INSTANCE_CUSTOM.b.
## Pass blood <= 0 and hits <= 0 to clear.
func set_unit_wounds(unit: int, blood: float, hits: int) -> void:
	var b := clampf(blood, 0.0, 1.0)
	var h := clampi(hits, 0, 8)
	var packed := 0.0
	if b <= 0.001 and h <= 0:
		_wounds.erase(unit)
	else:
		packed = -(1.0 + float(h) * 2.0 + b)
		_wounds[unit] = packed
	if _ensure_native() != null:
		_nat.anim_set_wound(unit, packed)
	_apply_wound_to_groups(unit, packed)


## Clears all live static-creature wounds and resets INSTANCE_CUSTOM.b to 0.0 on loaded groups.
func clear_wounds() -> void:
	if _wounds.is_empty():
		return
	var units: Array = _wounds.keys()
	_wounds.clear()
	if _ensure_native() != null:
		_nat.anim_clear_wounds()
	for unit_var in units:
		_apply_wound_to_groups(int(unit_var), 0.0)


func _register_wound_group(group: Group) -> void:
	if group == null or group.mm == null:
		return
	var wr: WeakRef = weakref(group)
	var seen_in_group := {}
	for i in group.units.size():
		var unit := int(group.units[i])
		if unit <= 0:
			continue
		var entries: Array = _wound_groups.get(unit, [])
		if not seen_in_group.has(unit):
			seen_in_group[unit] = true
			var kept: Array = []
			for entry in entries:
				var e: Array = entry
				var g: Group = (e[0] as WeakRef).get_ref() as Group
				if g != null and g != group and g.mm != null and g.mm != group.mm:
					kept.append(e)
			entries = kept
			_wound_groups[unit] = entries
		entries.append([wr, i])


func _apply_wound_to_groups(unit: int, packed: float) -> void:
	var entries_var: Variant = _wound_groups.get(unit)
	if not (entries_var is Array):
		return
	var entries: Array = entries_var
	var kept: Array = []
	for entry in entries:
		var e: Array = entry
		var g: Group = (e[0] as WeakRef).get_ref() as Group
		var idx := int(e[1])
		if g == null or g.mm == null or idx < 0 or idx >= g.units.size() or int(g.units[idx]) != unit:
			continue
		if idx >= g.customs.size() or idx >= g.mm.instance_count:
			continue
		kept.append(e)
		var c: Color = g.customs[idx]
		if c.b != packed:
			c.b = packed
			g.customs[idx] = c
			if g.mm.use_custom_data:
				g.mm.set_instance_custom_data(idx, c)
	if kept.is_empty():
		_wound_groups.erase(unit)
	elif kept.size() != entries.size():
		_wound_groups[unit] = kept


## The clock time now (seconds since this node started).
func now() -> float:
	return _time


## A wildcard may match both rigid pieces and skinned meshes. They use mutually
## exclusive shader paths, so an incompatible mode keeps the original driver.
static func _mode(part: ModelLibrary.AnimPart) -> String:
	if FactorioMotion.stands_still(part.model, part.kind):
		return "still"
	var mode := str(part.animation.get("mode", "default"))
	if part.kind == "baked":
		return "default" if mode == "spin" or mode == "cycle" else mode
	return "default" if mode == "baked" else mode


## What this node does with a group (KIND_*).
static func kind_of(group: Group) -> int:
	var part := group.part
	if part == null:
		if _is_worm(group):
			return KIND_WORM
		if _is_idle_rig(group):
			return KIND_STILL
		return KIND_GLOW
	var kind := part.kind
	if kind == "baked" and part.bake.has("action_clip") and _mode(part) != "still":
		return KIND_TURRET
	match _mode(part):
		"still":
			# Skinned parts need the shader to apply their bind pose even when stopped.
			return KIND_TIMED if kind == "baked" else KIND_STILL
		"spin", "cycle", "baked":
			return KIND_TIMED
		"hatch":
			if kind == "gate_door" or part.model.get_slice("@", 0) == "gate":
				return KIND_GATE
			if ROBOPORT_KINDS.has(kind):
				return KIND_ROBOPORT
			return KIND_SWITCH if kind == "switch" else KIND_HATCH
	if kind == "turret_head":
		return KIND_TURRET
	if kind == "headlight":
		return KIND_GLOW
	if kind == "still" or kind == "steer_front" or kind == "turret_barrel" or kind == "turret_coax" or kind == "tread_l" or kind == "tread_r" or kind == "tread":
		return KIND_STILL
	if WagonDoors.KINDS.has(kind):
		return KIND_STILL  # movers.gd moves them
	if kind.begins_with(COLLECTOR_PREFIX):
		return KIND_COLLECTOR
	if kind == "gate_door" or (kind == "baked" and part.model.get_slice("@", 0) == "gate"):
		return KIND_GATE
	if ModelLibrary.CYCLES.has(kind) or kind == "baked":
		return KIND_TIMED
	if ModelLibrary.HATCHES.has(kind):
		return KIND_HATCH
	if kind.begins_with("rock_"):
		return KIND_TIMED
	if ROBOPORT_KINDS.has(kind):
		return KIND_ROBOPORT
	if part.lit:
		return KIND_LIT
	if BOB_PHASE.has(kind):
		return KIND_TIMED
	if kind == "switch":
		return KIND_SWITCH
	return KIND_TIMED  # spinning


## A part's motion for the shader, once per part (parts are shared by every chunk drawing the
## model): AnimPart.motion, rate and phase (for linear parts: amount a second and when open), its
## materials' anim_* uniforms, and its mesh's bounds over the whole motion so it isn't culled.
static func setup_part(part: ModelLibrary.AnimPart) -> void:
	if part == null or part.motion >= 0:
		return
	var kind := part.kind
	var config := part.animation
	var mode := _mode(part)
	var motion := MOTION_NONE
	var wave := 0
	var amount := 1.0
	var speed := 0.0
	var open := 1.0
	var range_lo := 0.0
	var range_hi := 0.0
	var fake := Group.new()
	fake.part = part
	match kind_of(fake):
		KIND_TURRET:
			# The batch writes the exact normalized frame to INSTANCE_CUSTOM.g.
			if kind == "baked":
				motion = MOTION_BAKED_LINEAR
		KIND_TIMED:
			if kind == "baked":
				# One loop of the action a second at full speed is 1 / its length.
				motion = MOTION_BAKED
				part.rate = 1.0 / maxf(float(part.bake.get("duration", 1.0)), 0.01)
			elif mode == "cycle" or (mode == "default" and ModelLibrary.CYCLES.has(kind)):
				var c: Dictionary = ModelLibrary.CYCLES.get(kind, {})
				motion = MOTION_CYCLE
				part.rate = 1.0 / float(c.get("period", 1.0))
				part.phase = float(c.get("phase", 0.0))
				wave = int(WAVES.get(config.get("wave", c.get("wave", "out")), 0))
				amount = float(config.get("angle", c.get("angle", TAU if wave == 2 else 1.0)))
				range_lo = -amount if wave == 1 else 0.0
				range_hi = amount
			elif mode == "default" and kind.begins_with("rock_"):
				motion = MOTION_ROCK
				part.rate = -_turns(part.model, ROCK_DRIVER)
				amount = float(config.get("angle", ROCK_AMPLITUDE))
				range_lo = -amount
				range_hi = amount
			elif kind.begins_with("wheel"):
				# Only the Model packs preview times a wheel (movers.gd rolls them by the distance
				# driven): rolling forward at PREVIEW_ROLL_SPEED, its top towards the front (-Z).
				motion = MOTION_SPIN
				part.rate = -PREVIEW_ROLL_SPEED / (TAU * part.wheel_radius())
				range_hi = TAU
			elif mode == "default" and BOB_PHASE.has(kind):
				motion = MOTION_BOB
				part.rate = float(BOB_SPEEDS.get(part.model, 1.0))
				part.phase = float(BOB_PHASE[kind]) / TAU
				range_hi = 1.0
			else:
				# Clockwise seen from above (or from the east, for flywheels), as Factorio's turn.
				motion = MOTION_SPIN
				part.rate = -_turns(part.model, kind)
				range_hi = TAU
			if config.has("period"):
				part.rate = signf(part.rate) / float(config.period)
			part.rate *= float(config.get("speed", 1.0))
			part.phase = float(config.get("phase", part.phase))
			if mode == "still":
				part.rate = 0.0
				part.phase = 0.0
		KIND_LIT:
			motion = MOTION_LIT
		KIND_SWITCH:
			motion = MOTION_LINEAR
			speed = SWITCH_SPEED
		KIND_HATCH:
			var h := _hatch_defaults(part)
			motion = MOTION_BAKED_LINEAR if kind == "baked" else MOTION_LINEAR
			speed = 1.0 / float(h.get("time", 1.0))
			amount = float(h.get("angle", 1.0))
		KIND_ROBOPORT:
			motion = MOTION_FADE if kind == "charge" else MOTION_LINEAR
			speed = CHARGE_SPEED if kind == "charge" else (HATCH_SPEED if kind.begins_with("hatch_") else DOOR_SPEED)
			open = float(DOOR_OPEN.get(kind, 1.0))
		KIND_GATE:
			motion = MOTION_BAKED_LINEAR if kind == "baked" else MOTION_LINEAR
			speed = GATE_SPEED
	if motion == MOTION_LINEAR or motion == MOTION_FADE or motion == MOTION_BAKED_LINEAR:
		amount = float(config.get("angle", amount))
		if motion != MOTION_FADE:
			open = float(config.get("open", open))
		if config.has("time"):
			speed = open / float(config.time)
		speed *= absf(float(config.get("speed", 1.0)))
		part.rate = speed
		part.phase = open
		range_hi = open * amount if motion == MOTION_LINEAR else 0.0
	part.motion = motion
	if motion == MOTION_NONE or part.mesh == null:
		return
	_shader_for_part(part, wave, amount, speed, open)
	_part_bounds(part, minf(range_lo, range_hi), maxf(range_lo, range_hi), wave)


## `mesh` as one timed instance with `custom` (the shader's clock data), for a part drawn on its own: the
## Model packs preview's and a vehicle's clip. A new instance's transform is zeros, which would draw the
## part collapsed to a point: it is set here.
static func timed_mesh(mesh: Mesh, custom: Color) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = 1
	mm.set_instance_transform(0, Transform3D.IDENTITY)
	mm.set_instance_custom_data(0, custom)
	return mm


static func _shader_for_part(part: ModelLibrary.AnimPart, wave: int, amount: float, speed: float, open: float) -> void:
	var kind := part.kind
	var motion := part.motion
	var axis := part.axis.normalized() if part.axis != Vector3.ZERO else Vector3.UP
	for i in part.mesh.get_surface_count():
		var m := part.mesh.surface_get_material(i) as ShaderMaterial
		if m == null:
			continue
		m.set_shader_parameter("anim_mode", motion)
		m.set_shader_parameter("anim_wave", wave)
		m.set_shader_parameter("anim_rate", part.rate if motion < MOTION_LIT or motion == MOTION_BAKED else 0.0)
		if motion == MOTION_BAKED or motion == MOTION_BAKED_LINEAR:
			m.set_shader_parameter("bake_tex", part.bake["tex"])
			m.set_shader_parameter("bake_frames", int(part.bake["frames"]))
			m.set_shader_parameter("bake_fixed_joints", int(part.bake.get("fixed_joints", 0)))
			m.set_shader_parameter("bake_snap", float(part.bake.get("snap", -2.0)))
		m.set_shader_parameter("anim_amount", amount)
		m.set_shader_parameter("anim_slide", part.slide)
		m.set_shader_parameter("anim_axis", axis)
		m.set_shader_parameter("anim_pivot", Projection(part.pivot))
		m.set_shader_parameter("anim_unpivot", Projection(part.pivot.affine_inverse()))
		m.set_shader_parameter("anim_speed", speed)
		m.set_shader_parameter("anim_open", open)
		m.set_shader_parameter("anim_flicker", bool(part.animation.get("flicker", FLICKER.has(kind))))
		m.set_shader_parameter("anim_strike", kind == "lit_strike")
		if ModelLibrary.rocket_vfx_enhanced and _silo_door(part):
			var hole := part.silo_hole
			if hole.z <= 0.0:
				hole = ModelLibrary.silo_hole_spec(part.model if part.model != "" else "rocket-silo")
			m.set_shader_parameter("anim_clip_center", Vector3(hole.x, hole.y, hole.z + 0.06))
			OpaqueFade.pin(m)  # the hole is a discard: this material keeps the whole shader (--opaque-early-z)
		else:
			m.set_shader_parameter("anim_clip_center", Vector3.ZERO)


static func _part_bounds(part: ModelLibrary.AnimPart, aabb_lo: float, aabb_hi: float, wave: int) -> void:
	if aabb_hi > aabb_lo and part.mesh is ArrayMesh:
		var rest := part.mesh.get_aabb()
		var box := rest
		var steps := 16 if part.motion == MOTION_SPIN or wave == 2 else 8
		var margin := 0.05
		if part.slide != Vector3.ZERO:
			steps = 1  # endpoints bound every point of a straight stroke
		elif not part.animation.is_empty():
			# Even a long arm between samples stays inside this arc-to-chord margin.
			if aabb_hi - aabb_lo >= TAU:
				aabb_lo = 0.0
				aabb_hi = TAU
			var local := part.pivot.affine_inverse() * rest
			var radius := local.position.abs().max(local.end.abs()).length()
			var scale := part.pivot.basis.transposed()
			radius *= maxf(scale.x.length(), maxf(scale.y.length(), scale.z.length()))
			margin = maxf(margin, radius * (1.0 - cos((aabb_hi - aabb_lo) * 0.5 / steps)))
		for s in steps + 1:
			box = box.merge(part.turned(lerpf(aabb_lo, aabb_hi, float(s) / steps)) * rest)
		(part.mesh as ArrayMesh).custom_aabb = box.grow(margin)


static func _silo_door(part: ModelLibrary.AnimPart) -> bool:
	return ModelLibrary.is_silo_door(part)


static func _hatch_defaults(part: ModelLibrary.AnimPart) -> Dictionary:
	var fallback := "door_silo_e" if _silo_door(part) else "hatch_bay"
	return ModelLibrary.HATCHES.get(part.kind, ModelLibrary.HATCHES[fallback])


## Belts and loaders always run (their surfaces always scroll): a modeller's baked animation (its
## rollers) does too. A splitter's structure moves only while items pass through it (the mod's `st`,
## as Factorio's structure_animation_movement_cooldown), but its belts always run.
static func _always_baked(part: ModelLibrary.AnimPart) -> bool:
	if part.kind != "baked":
		return false
	return _splitter_roller(part) or ((part.model.contains("belt") or part.model.contains("loader")) and not part.model.contains("splitter"))


## A roller of a modeller's splitter: it runs when the splitter's other parts don't, so it has a
## motion of its own (State.rollers).
static func _splitter_roller(part: ModelLibrary.AnimPart) -> bool:
	return part.kind == "baked" and part.roller and part.model.contains("splitter")


## Turns a second at full speed of a spinning part kind on a model.
static func _turns(model: String, kind: String) -> float:
	return float(MODEL_SPEEDS.get(model, SPIN_SPEEDS.get(kind, SPIN_SPEEDS_EXTRA.get(kind, DEFAULT_SPIN))))


## Draws a new group's instances where their entities' states have them now (chunk_view.gd, after
## filling its MultiMesh with the entities' transforms and `customs` with custom_for's). Without an
## animator they stay at rest.
static func _write_buf_xform(group: Group, i: int, t: Transform3D) -> void:
	var b: Basis = t.basis
	var o: Vector3 = t.origin
	var k: int = i * group._stride
	group._buf[k + 0] = b.x.x
	group._buf[k + 1] = b.y.x
	group._buf[k + 2] = b.z.x
	group._buf[k + 3] = o.x
	group._buf[k + 4] = b.x.y
	group._buf[k + 5] = b.y.y
	group._buf[k + 6] = b.z.y
	group._buf[k + 7] = o.y
	group._buf[k + 8] = b.x.z
	group._buf[k + 9] = b.y.z
	group._buf[k + 10] = b.z.z
	group._buf[k + 11] = o.z


static func _write_buf_custom(group: Group, i: int, c: Color) -> void:
	var k: int = i * group._stride + group._custom_off
	group._buf[k + 0] = c.r
	group._buf[k + 1] = c.g
	group._buf[k + 2] = c.b
	group._buf[k + 3] = c.a


static func place_into_buffer(group: Group, anim: Node, working: Dictionary, buf: PackedFloat32Array,
		stride: int, custom_off: int) -> PackedFloat32Array:
	group._buf = buf
	group._stride = stride
	group._custom_off = custom_off
	place(group, anim, working)
	var out := group._buf
	group._buf = PackedFloat32Array()
	group._stride = 0
	group._custom_off = 0
	return out


static func place(group: Group, anim: Node, working: Dictionary) -> void:
	setup_part(group.part)
	group.kind = kind_of(group)
	if group.kind == KIND_TURRET and group.part.bake.has("action_clip"):
		# A baked rig still uses the CPU for yaw. Its shader needs the timed
		# layout (phase in green, negative blue) even on the first idle draw.
		group.customs.fill(Color(0, 0, -1, 1))
		group.clip_colors.clear()
	group.state_key = _state_key(group.part)
	if group.kind == KIND_HATCH:
		var h := _hatch_defaults(group.part)
		group.silo_door = _silo_door(group.part)
		group.reach = float(group.part.animation.get("reach", h.reach))
		group.types = group.part.animation.get("types", h.types)
	elif group.kind == KIND_ROBOPORT:
		var reach := HATCH_NEAR if group.part.kind.begins_with("hatch_") else ROBOT_NEAR
		group.reach = float(group.part.animation.get("reach", reach))
	group.woundable = _is_woundable(group)
	group.look = randf() * TURRET_LOOK  # a new chunk's groups look on different frames
	if anim != null:
		anim._place(group, working)
		return
	if group.part != null and group.part.upright:
		if group._stride > 0:
			for i in group.bases.size():
				_write_buf_xform(group, i, group.bases[i])
		else:
			for i in group.bases.size():
				group.mm.set_instance_transform(i, group.bases[i])
	# Nothing moves them: at rest, lit parts hidden (custom_for's data, as parts turned on the CPU read it).
	for i in group.keys.size():
		if group.part != null and group.part.lit:
			var hidden_t: Transform3D = group.bases[i] * ModelLibrary.HIDDEN
			if group._stride > 0:
				_write_buf_xform(group, i, hidden_t)
			else:
				group.mm.set_instance_transform(i, hidden_t)
		if group._stride > 0:
			_write_buf_custom(group, i, group.customs[i])
		else:
			group.mm.set_instance_custom_data(i, group.customs[i])


static func _lit_mask_of(part: ModelLibrary.AnimPart) -> int:
	if part == null or not LIT_STATES.has(part.kind):
		return 0
	var mask := 0
	for v in LIT_STATES[part.kind] as Array:
		var sv := int(v)
		if sv >= 1 and sv <= 30:
			mask |= (1 << sv)
	return mask


static func _group_part_flags(group: Group) -> Array:
	var part := group.part
	if write_hoist and group._part_known:
		return [group._p_always, group._p_roller, group._p_scatter, group._p_lit_mask]
	var always := part != null and (ALWAYS_ON.has(part.kind) or ALWAYS_MOVING.has(part.model) or _always_baked(part))
	var roller := part != null and _splitter_roller(part)
	var scatter := part != null and ModelLibrary.CYCLES.has(part.kind) and bool(ModelLibrary.CYCLES[part.kind].get("scatter", false))
	if part != null and not part.animation.is_empty():
		# Native motion is shared per entity. Its second clock (splitter rollers) lets an
		# always-running part coexist with the machine's working parts, even when idle.
		var usual := always and not roller
		always = bool(part.animation.get("always", always))
		roller = always != usual
		scatter = bool(part.animation.get("scatter", scatter)) and part.animation.get("mode") != "still"
	var mask := _lit_mask_of(part)
	if write_hoist:
		group._part_known = true
		group._p_always = always
		group._p_roller = roller
		group._p_scatter = scatter
		group._p_lit_mask = mask
	return [always, roller, scatter, mask]


func _place_group_native(group: Group, working: Dictionary) -> void:
	var nat := _ensure_native()
	var part := group.part
	var flags := _group_part_flags(group)
	var has_part := part != null
	var part_kind := group.state_key
	var part_rate := part.rate if has_part else 0.0
	var part_phase := part.phase if has_part else 0.0
	var upright := has_part and part.upright
	var mm_rid: MultiMesh = group.mm
	var w_ents: Dictionary = world.entities if world != null and world.get("entities") != null else {}
	var res: Array = nat.anim_place_group(group.kind, group.keys, group.units, group.stateful,
		group.hint_sg, group.bases, group.customs, working, arm_working, heat_working, w_ents, _wounds,
		has_part, part_kind, part_rate, part_phase, bool(flags[0]), bool(flags[1]), bool(flags[2]),
		upright, group.silo_door, int(flags[3]), group.woundable, _time, _epoch, mm_rid,
		group._buf, group._stride, group._custom_off)
	writes += int(res[0])
	group.customs = res[1]
	if group._stride > 0:
		group._buf = res[2]


func _write_indices_native(group: Group, indices: PackedInt32Array, working: Dictionary) -> void:
	if indices.is_empty():
		return
	var nat := _ensure_native()
	var part := group.part
	var flags := _group_part_flags(group)
	var has_part := part != null
	var part_kind := group.state_key
	var part_rate := part.rate if has_part else 0.0
	var part_phase := part.phase if has_part else 0.0
	var mm_rid: MultiMesh = group.mm
	var w_ents: Dictionary = world.entities if world != null and world.get("entities") != null else {}
	var res: Array = nat.anim_write_indices(indices, group.kind, group.keys, group.units, group.stateful,
		group.hint_sg, group.customs, working, arm_working, heat_working, w_ents, _wounds,
		has_part, part_kind, part_rate, part_phase, bool(flags[0]), bool(flags[1]), bool(flags[2]),
		group.silo_door, int(flags[3]), group.woundable, _time, _epoch, mm_rid,
		group._buf, group._stride, group._custom_off)
	writes += int(res[0])
	group.customs = res[1]
	if group._stride > 0:
		group._buf = res[2]


func _place(group: Group, working: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	group.epoch = _epoch
	var woundable: bool = group.woundable or _is_woundable(group)
	group.woundable = woundable
	if woundable:
		_register_wound_group(group)
	if group.stateful.has(STATE_ARM):
		for i in group.units.size():
			if group.stateful[i] == STATE_ARM:
				_arm_units[group.units[i]] = true
	if group.kind == KIND_GLOW and heat_glow and not heat_whole and group.stateful.has(STATE_REPORTED):
		for unit in group.units:
			if not heat_working.has(unit) and _is_heat_boiler(unit):
				heat_working[unit] = HEAT_GUESS_BASE + roundi(heat_part(HEAT_RANGE, HEAT_UNHEARD) * HEAT_STEPS)
	if group.stateful.has(STATE_POWER):
		for i in group.units.size():
			if group.stateful[i] == STATE_POWER:
				_note_power(group.units[i])
	_place_group_native(group, working)
	write_usec += Time.get_ticks_usec() - t0


## Writes instance i's custom data from its entity's state now (a timed group's).
func _write(group: Group, i: int, working: Dictionary) -> void:
	_write_indices_native(group, PackedInt32Array([i]), working)


func _state(key) -> State:
	_ensure_native().anim_ensure_key(key)
	var st: State = _states.get(key)
	if st == null:
		st = State.new()
		st._key = key
		_states[key] = st
		_state_keys.append(key)
	return st


## Two hatches of the same kind can have different speeds or triggers in one pack.
## Keep each opening independent. Lit and other named parts retain native semantics.
static func _state_key(part: ModelLibrary.AnimPart) -> String:
	if part == null:
		return ""
	if not part.animation.is_empty() and not part.node_name.is_empty() and \
			part.motion in [MOTION_LINEAR, MOTION_FADE, MOTION_BAKED_LINEAR]:
		return part.node_name
	return part.kind


## A linear part's [at, amount then, open], opening or closing from where it is now when `open`
## differs (with `apply`); new ones start shut.
func _linear(st: State, part: ModelLibrary.AnimPart, apply: bool, open: bool) -> Array:
	return _ensure_native().anim_get_linear(st._key, _state_key(part), _time, part.rate, part.phase, apply, open)


## How far open a linear part is at time t (AnimPart.rate: amount a second; phase: when open).
static func _amount(l: Array, part: ModelLibrary.AnimPart, t: float) -> float:
	return move_toward(float(l[1]), part.phase if l[2] else 0.0, part.rate * (t - float(l[0])))


## The mod reported a new working state for an entity (world.gd `st`): its parts and glow ease
## towards it in the shader from now.
func state_changed(rec) -> void:
	if world == null or rec == null:
		return
	state_serial += 1
	SoundNotes.state_changed(rec, int(world.working.get(rec.unit, 0)))
	var cv = world.chunks.get(rec.chunk)
	if cv == null or cv.anim_groups.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var working: Dictionary = world.working
	for group: Group in cv.anim_groups:
		if group.kind == KIND_GLOW or group.kind == KIND_TIMED or group.kind == KIND_LIT or group.kind == KIND_SWITCH:
			var idxs: Array = group.indices_of(rec.key)
			if not idxs.is_empty():
				_write_indices_native(group, PackedInt32Array(idxs), working)
		elif group.silo_door:
			for i in group.indices_of(rec.key):
				var base := group.bases[i]
				var at := Vector2(base.origin.x, base.origin.z)
				var near: bool = movers != null and not movers.pick(at, group.reach, group.types).is_empty()
				_set_open(group, i, group.keys[i], _silo_open(int(group.units[i]), at, near))
	var spent := Time.get_ticks_usec() - t0
	write_usec += spent
	if Probing.on and "prof" in world:
		world.prof["anim_states"] = int(world.prof.get("anim_states", 0)) + spent


## How fast a machine runs, in sixteenths (world.gd `mst`), before its instances are made.
func set_speed(unit: int, sixteenths: int) -> void:
	if half_data:
		return
	var nat := _ensure_native()
	if nat != null and nat.has_method(&"anim_set_speed"):
		nat.anim_set_speed(unit, sixteenths)


## The same for one that is drawn: its moving parts go on from where they are at that speed.
func speed_changed(rec, sixteenths: int) -> void:
	set_speed(rec.unit, sixteenths)
	var cv = world.chunks.get(rec.chunk) if world != null and not half_data else null
	if cv == null:
		return
	var t0 := Time.get_ticks_usec()
	for group: Group in cv.anim_groups:
		if group.kind == KIND_TIMED:
			var idxs: Array = group.indices_of(rec.key)
			if not idxs.is_empty():
				_write_indices_native(group, PackedInt32Array(idxs), world.working)
	write_usec += Time.get_ticks_usec() - t0


## A lightning strike landed (ui_model.gd lightning_struck): attractors there light up.
func strike(at: Vector2, caught := true) -> void:
	if not caught or world == null:
		return
	var nat := _ensure_native()
	var c := Vector2i(floori(at.x / 32.0), floori(at.y / 32.0))
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cv = world.chunks.get(c + Vector2i(dx, dy))
			if cv == null:
				continue
			for group: Group in cv.anim_groups:
				if group.kind != KIND_LIT or group.part.kind != "lit_strike":
					continue
				var hit_idxs := PackedInt32Array()
				for i in group.keys.size():
					var o := group.bases[i].origin
					if Vector2(o.x, o.z).distance_to(at) <= STRIKE_REACH:
						nat.anim_set_strike(group.keys[i], _time)
						hit_idxs.append(i)
				if not hit_idxs.is_empty():
					_write_indices_native(group, hit_idxs, world.working)


## The shader's two clocks now (f3d_anim_time): seconds since the latest even and odd epoch began.
func clock() -> Vector2:
	var cur := _time - _epoch * EPOCH
	return Vector2(cur, cur + EPOCH) if _epoch % 2 == 0 else Vector2(cur + EPOCH, cur)


## An animator out of the world (the Model packs window's preview, preview_anim.gd) on a clock it is
## given: time `t`, on the same epochs; the shader's clock written only with `drive` (when no world's
## animator writes it). Whether that changed the epoch (its instances are then written again).
func set_time(t: float, drive := true) -> bool:
	var was := _epoch
	_time = t
	if drive:
		_update_clock()
	else:
		_epoch = int(floor(_time / EPOCH))
	return _epoch != was


func _update_clock() -> void:
	var k := int(floor(_time / EPOCH))
	if k != _epoch:
		_epoch = k
		_migrate = world.chunks.keys() if world != null else []
	RenderingServer.global_shader_parameter_set(&"f3d_anim_time", clock())


## Moves groups not yet on the current epoch's clock onto it, within MIGRATE_USEC.
func _migrate_some() -> void:
	var t0 := Time.get_ticks_usec()
	while not _migrate.is_empty() and Time.get_ticks_usec() - t0 < MIGRATE_USEC:
		var cv = world.chunks.get(_migrate[-1])
		var done := true
		if cv != null:
			for group: Group in cv.anim_groups:
				if group.epoch == _epoch or group.kind <= KIND_STILL and group.kind != KIND_GLOW:
					continue
				_place_group_native(group, world.working)
				group.epoch = _epoch
				if Time.get_ticks_usec() - t0 >= MIGRATE_USEC:
					done = false
					break
		if done:
			_migrate.pop_back()
	write_usec += Time.get_ticks_usec() - t0
	if not _migrate.is_empty() or Time.get_ticks_usec() - t0 > 50:
		preload("res://scripts/world/frame_budget.gd").spent(&"anim_migrate", Time.get_ticks_usec() - t0, _migrate.size())


## Whether _process ticks a group of this kind (the filter its loop applies).
static func is_ticked_kind(kind: int) -> bool:
	return not (kind < KIND_WORM or kind == KIND_STILL or kind == KIND_TIMED or kind == KIND_LIT or kind == KIND_SWITCH)


func _process(delta: float) -> void:
	if not MomentHold.on:
		_time += delta  # a screenshot's moment: every moving part stands still
	_update_clock()
	if world == null:
		return
	if movers == null and world.get_parent() != null:
		movers = world.get_parent().get_node_or_null("Movers")
	if not _migrate.is_empty():
		_migrate_some()
	if machine_mask == null:
		machine_mask = load("res://scripts/world/machine_reactive.gd").new()  # (it preloads this script)
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera != null:
		machine_mask.step(world.chunks, camera.global_position)
	var focus: Vector2 = world.focus()
	var timing := Probing.on
	var spent := {}  # KIND_* -> microseconds this frame (world.prof, for --stutter-probe)
	var bc: Variant = world.get("behind_cull")
	var arm_groups: Array = []  # collectors' arms: moved and placed all at once, below
	var check_behind: bool = ViewPriority.tight_cull and bc != null and is_instance_valid(bc) and bc.is_active()
	var can_native_bc: bool = not check_behind or (bc is Object and ("_hidden" in bc))
	var nat := _ensure_native() if (native_main_trim and can_native_bc) else null
	if nat != null:
		var bc_hidden: Dictionary = bc._hidden if check_behind else {}
		var bc_to_hide: Dictionary = bc._to_hide if check_behind else {}
		var bc_to_show: Dictionary = bc._to_show if check_behind else {}
		var use_reg: bool = tick_groups and _tick_reg_active and _tick_reg_chunks.size() == int(world.chunks.size())
		var sel: Array
		var sel_slots := PackedInt32Array()
		if use_reg:
			sel = nat.anim_tick_select_registered(focus, RADIUS, TURRET_RADIUS, delta, check_behind,
				bc_hidden, bc_to_hide, bc_to_show)
			sel_slots = sel[2]
		else:
			sel = nat.anim_tick_scan_grid(world.chunks, focus, RADIUS, TURRET_RADIUS, tick_groups,
				check_behind, bc_hidden, bc_to_hide, bc_to_show)
		var sel_groups: Array = sel[0]
		var sel_kinds: PackedInt32Array = sel[1]
		for gi in sel_groups.size():
			var group: Group = sel_groups[gi]
			var kind := sel_kinds[gi]
			if use_reg and sel_slots[gi] >= 0:
				var sl := sel_slots[gi]
				group._look_slot = -1
				group.look = 0.0
				group._look_slot = sl
			var t0 := Time.get_ticks_usec() if timing else 0
			match kind:
				KIND_TURRET:
					_turrets(group, delta)
				KIND_COLLECTOR:
					arm_groups.append(group)
				KIND_WORM:
					_worms(group, focus, delta)
				KIND_HATCH:
					_hatch(group, delta)
				KIND_ROBOPORT:
					_roboport(group, delta)
				KIND_GATE:
					_gates(group, focus, delta)
			if timing:
				spent[kind] = int(spent.get(kind, 0)) + Time.get_ticks_usec() - t0
	else:
		var lo := Vector2i(floori((focus.x - TURRET_RADIUS) / 32.0), floori((focus.y - TURRET_RADIUS) / 32.0))
		var hi := Vector2i(floori((focus.x + TURRET_RADIUS) / 32.0), floori((focus.y + TURRET_RADIUS) / 32.0))
		for cy in range(lo.y, hi.y + 1):
			for cx in range(lo.x, hi.x + 1):
				var c := Vector2i(cx, cy)
				if check_behind and bc.hidden(c):
					continue
				var cv = world.chunks.get(c)
				if cv == null:
					continue
				var ticked: Array = cv.anim_tick_groups if tick_groups else cv.anim_groups
				if ticked.is_empty():
					continue
				var rect := Rect2(Vector2(cx, cy) * 32.0, Vector2(32.0, 32.0))
				var dist := focus.clamp(rect.position, rect.end).distance_to(focus)
				if dist > TURRET_RADIUS:
					continue
				var near := dist <= RADIUS
				for group: Group in ticked:
					if not near and group.kind != KIND_TURRET and not group.silo_door:
						continue
					if group.kind < KIND_WORM or group.kind == KIND_STILL or group.kind == KIND_TIMED or group.kind == KIND_LIT or group.kind == KIND_SWITCH:
						continue
					var t0 := Time.get_ticks_usec() if timing else 0
					match group.kind:
						KIND_TURRET:
							_turrets(group, delta)
						KIND_COLLECTOR:
							arm_groups.append(group)
						KIND_WORM:
							_worms(group, focus, delta)
						KIND_HATCH:
							_hatch(group, delta)
						KIND_ROBOPORT:
							_roboport(group, delta)
						KIND_GATE:
							_gates(group, focus, delta)
					if timing:
						spent[group.kind] = int(spent.get(group.kind, 0)) + Time.get_ticks_usec() - t0
	if collectors != null and not arm_groups.is_empty():
		var t1 := Time.get_ticks_usec() if timing else 0
		collectors.step_groups(arm_groups, delta)
		if timing:
			spent[KIND_COLLECTOR] = int(spent.get(KIND_COLLECTOR, 0)) + Time.get_ticks_usec() - t1
	if timing and "prof" in world:
		for kind in spent:
			var key: String = PROF_KEYS[kind]
			world.prof[key] = int(world.prof.get(key, 0)) + int(spent[kind])
	_cleanup_timer += delta
	if _cleanup_timer >= CLEANUP_INTERVAL:
		_cleanup_timer = 0.0
		if sweep_old:
			_cleanup_all()
		elif _sweep_at < 0:
			_sweep_at = 0
			_sweep_stage = 0
		if _unit_sweep.is_empty():
			_unit_sweep = _arm_units.keys() + _power_units.keys()
	if _sweep_at >= 0:
		sweep_some(SWEEP_USEC)
	if not _unit_sweep.is_empty():
		_forget_units(SWEEP_USEC)


## Forgets every state, wound and wound group of an entity no longer in the world, in one go
## (`--anim-sweep=old`).
func _cleanup_all() -> void:
	if world == null:
		return
	var entities: Dictionary = world.entities if world.get("entities") != null else {}
	var removed: PackedInt64Array = _ensure_native().anim_cleanup_all(entities, _state_keys, _states, _wounds, _wound_groups)
	if turrets != null:
		for k in removed:
			turrets.call("forget", int(k))


## The spread cleanup: walks on for about `usec` microseconds (0: to the end), forgetting the states,
## wounds and wound groups of entities no longer in the world, as _cleanup_all does. Whether the pass
## is still going. A state is checked once per pass; one made during the pass is checked next time.
func sweep_some(usec: int) -> bool:
	if _sweep_at < 0 or world == null:
		_sweep_at = -1
		return false
	var res: Array = _ensure_native().anim_sweep_some(world.entities, _state_keys, _states, _wounds,
		_wound_groups, _sweep_at, _sweep_stage, _sweep_wounds, _sweep_wound_groups, usec)
	var going: bool = bool(res[0])
	_sweep_at = int(res[1])
	_sweep_stage = int(res[2])
	var removed: PackedInt64Array = res[3]
	if turrets != null and not removed.is_empty():
		for k in removed:
			turrets.call("forget", int(k))
	return going


## For about `usec` microseconds: drops from _arm_units and _power_units (and the latter's heat_working) the
## entities no longer in the world, so a long game's lists don't only grow and a `ht` doesn't walk the gone.
## One that comes back is noted again as its group is made (_place).
func _forget_units(usec: int) -> void:
	var start := Time.get_ticks_usec()
	var done := 0
	while not _unit_sweep.is_empty():
		var unit: int = _unit_sweep.pop_back()
		if not world.entities.has(unit):
			_arm_units.erase(unit)
			if _power_units.erase(unit):
				heat_working.erase(unit)
		done += 1
		if done % 64 == 0 and Time.get_ticks_usec() - start >= usec:
			return


## How many entity states it holds (tests and probes).
func state_count() -> int:
	return maxi(_states.size(), _ensure_native().anim_state_count())


## 0..1 factor for whether a mining drill's animated drill bit is currently plunged down in the ore.
## Returns 1.0 for drills without vertical plunge animation (e.g. spin-only drills).
func drill_plunge_factor(unit: int, proto_name: String) -> float:
	var parts: Array = ModelLibrary.parts_for(proto_name)
	for p in parts:
		if p is ModelLibrary.AnimPart:
			var part := p as ModelLibrary.AnimPart
			if part.kind == "baked" and not part.bake.is_empty():
				var dd: Variant = part.bake.get("drill_down")
				if dd is PackedFloat32Array and not (dd as PackedFloat32Array).is_empty():
					var arr := dd as PackedFloat32Array
					var dist: float = _ensure_native().anim_dist_at(unit, _time)
					if dist < 0.0:
						return 1.0
					var loops := fposmod(part.rate * dist + part.phase, 1.0)
					var idx := int(loops * float(arr.size())) % arr.size()
					return float(arr[idx])
	return 1.0


## Opens or shuts instance i of a linear group, writing it only when that changes.
func _set_open(group: Group, i: int, key: Variant, open: bool) -> void:
	var nat := _ensure_native()
	var part := group.part
	var l: Array = nat.anim_get_linear(key, group.state_key, _time, part.rate, part.phase, false, false)
	if bool(l[2]) == open:
		return
	nat.anim_get_linear(key, group.state_key, _time, part.rate, part.phase, true, open)
	_write_indices_native(group, PackedInt32Array([i]), world.working if world != null else {})


## Whether a near-checked group looks this frame: every TURRET_LOOK or so, each group on its own beat.
static func _looks(group: Group, delta: float) -> bool:
	group.look -= delta
	if group.look > 0.0:
		return false
	group.look = TURRET_LOOK * randf_range(0.8, 1.2)
	return true


## Hatches: open while a mover of the hatch's types is within its reach (movers.gd), closed
## after, at the hatch's speed.
func _hatch(group: Group, delta: float) -> void:
	if not _looks(group, delta):
		return
	var n := group.keys.size()
	var open_flags := PackedByteArray()
	open_flags.resize(n)
	for i in n:
		var base := group.bases[i]
		var at := Vector2(base.origin.x, base.origin.z)
		var near: bool = movers != null and not movers.pick(at, group.reach, group.types).is_empty()
		if group.silo_door:
			near = _silo_open(int(group.units[i]), at, near)
		else:
			SoundNotes.door([group.keys[i], "hatch"], int(group.units[i]), near, base.origin, "ho", "hc")
		open_flags[i] = 1 if near else 0
	var part := group.part
	var mm_rid: MultiMesh = group.mm
	var working_dict: Dictionary = world.working if world != null else {}
	var res: Array = _ensure_native().anim_step_hatches(group.keys, group.units, group.stateful,
		group.customs, mm_rid, working_dict, group.state_key, part.rate, part.phase, _time, _epoch,
		open_flags, group.woundable, _wounds)
	writes += int(res[0])
	group.customs = res[1]


## A silo's doors go by where its rocket is (`st`, rockets.gd), and stay open for a launch still in
## the shaft. A bridge that doesn't say keeps them open while a rocket stands there (`rocket_near`).
func _silo_open(unit: int, at: Vector2, rocket_near: bool) -> bool:
	if rockets != null and rockets.in_shaft(at):
		return true
	var phase := int(world.working.get(unit, 0)) if world != null else 0
	if phase >= SILO_OPENING:
		return phase != SILO_CLOSING
	return rocket_near


## Sets instance i's transform, only when it changed (an idle turret's head or folded arm stays put).
static func _draw_at(group: Group, i: int, xf: Transform3D) -> void:
	if group.drawn.size() != group.keys.size():
		group.drawn.resize(group.keys.size())
		group.drawn.fill(Transform3D(Basis.from_scale(Vector3.ZERO), Vector3.ZERO))
	if group.drawn[i] != xf:
		group.drawn[i] = xf
		group.mm.set_instance_transform(i, xf)


## Turret heads: turned, raised and fired by turrets.gd from the mod's turret states.
func _turrets(group: Group, delta: float) -> void:
	if turrets == null:
		return
	if turrets.has_method(&"step_group"):
		turrets.step_group(group, delta)
		return
	var part := group.part
	for i in group.keys.size():
		var base := group.bases[i]
		var xf: Transform3D = turrets.call("head_transform", int(group.units[i]), part, base, delta)
		_draw_at(group, i, base * xf)


## Roboport doors, open while a robot lands or starts, their charging lights, lit while one charges, and logistic
## chests' hatches, open while one takes or brings (movers.gd robot_at_work).
func _roboport(group: Group, delta: float) -> void:
	if not _looks(group, delta):
		return
	var asks := movers != null and movers.has_method("robot_near")
	var works := not robot_doors_near and movers != null and movers.has_method("robot_at_work")
	var own := HATCH_OWN if group.part.kind.begins_with("hatch_") else ROBOPORT_OWN
	var n := group.keys.size()
	var near_flags := PackedByteArray()
	near_flags.resize(n)
	var looked_now := PackedByteArray()
	looked_now.resize(n)
	for i in n:
		looked_now[i] = 1
		if works:
			near_flags[i] = 1 if movers.robot_at_work(group.bases[i].origin, group.reach, own, group.part.kind == "charge") else 0
		else:
			near_flags[i] = 1 if (asks and movers.robot_near(group.bases[i].origin, group.reach)) else 0
		if group.part.kind == "door_n":
			SoundNotes.door([group.keys[i], "door"], int(group.units[i]), near_flags[i] == 1, group.bases[i].origin, "op", "cl")
		elif group.part.kind == "hatch_e":
			SoundNotes.door([group.keys[i], "hatch"], int(group.units[i]), near_flags[i] == 1, group.bases[i].origin, "rd", "")
	var part := group.part
	var mm_rid: MultiMesh = group.mm
	var working_dict: Dictionary = world.working if world != null else {}
	var res: Array = _ensure_native().anim_step_roboports(group.keys, group.units, group.stateful,
		group.customs, mm_rid, working_dict, group.state_key, part.rate, part.phase, _time, _epoch,
		TURRET_LOOK * 0.7, near_flags, looked_now, group.woundable, _wounds)
	writes += int(res[0])
	group.customs = res[1]


## Gate doors: with a real state from the bridge (world.working, GATE_*), they follow it: open while it opens
## or is open, at the gate's speed, drawn at once where it settled (a gate coming into view already open is
## drawn open). Without one: open (sunk) while the client's own character (every frame) or a friendly vehicle
## (looked for every TURRET_LOOK or so; flying robots don't open gates, as in Factorio) is near, at the gate's
## speed; closed again once it has gone. A character riding is the vehicle's mover; a vehicle's reach grows with
## its speed (GATE_LEAD). `--gate-open=old`: the focus stands for the character and robots count.
## `--gate-state=guess`: always the guess, with the fixed vehicle reach.
func _gates(group: Group, focus: Vector2, delta: float) -> void:
	var look := _looks(group, delta) and movers != null and movers.has_method("friendly_near")
	var me := focus if gate_old else character_at
	var real: Dictionary = world.working if world != null and not gate_guess else {}
	var lead := not gate_guess and not gate_old and movers != null and movers.has_method("friendly_near_moving")
	var n := group.keys.size()
	var near_flags := PackedByteArray()
	if look:
		near_flags.resize(n)
		for i in n:
			var unit := int(group.units[i]) if i < group.units.size() else 0
			if unit > 0 and real.has(unit):
				continue
			var base := group.bases[i]
			var from := Vector3(base.origin.x, 0.0, base.origin.z)
			var is_near: bool = movers.friendly_near_moving(from, GATE_VEHICLE_REACH, GATE_LEAD, false) if lead \
				else movers.friendly_near(from, GATE_VEHICLE_REACH, gate_old)
			near_flags[i] = 1 if is_near else 0
	var part := group.part
	var mm_rid: MultiMesh = group.mm
	var res: Array = _ensure_native().anim_step_gates(group.keys, group.units, group.bases,
		group.stateful, group.customs, mm_rid, real, group.state_key, part.rate, part.phase,
		_time, _epoch, me, gate_guess, look, near_flags, group.woundable, _wounds)
	writes += int(res[0])
	group.customs = res[1]


static func _rig_mode(group: Group) -> int:
	# A mesh without a rig (or no mesh yet) has no rig_mode, which comes back null.
	var mesh := group.mm.mesh if group.mm != null else null
	if mesh == null:
		return 0
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m == null:
			continue
		var mode: Variant = m.get_shader_parameter("rig_mode")
		if mode != null and int(mode) != 0:
			return int(mode)
	return 0


static func _is_worm(group: Group) -> bool:
	return _rig_mode(group) == 4


static func _is_idle_rig(group: Group) -> bool:
	return _rig_mode(group) == 2


static func _is_woundable(group: Group) -> bool:
	if group.part != null:
		return false
	var mode := _rig_mode(group)
	return mode == 2 or mode == 4


## Worms: folded (0), prepared (1) or attacking (2), in the instance's custom data, moving
## between them at Factorio's speeds; attacking ones turn to face their target.
func _worms(group: Group, focus: Vector2, delta: float) -> void:
	var height := group.mm.mesh.get_aabb().end.y
	var ranges: Array = WORM_RANGES[0]
	for r in WORM_RANGES:
		ranges = r
		if height < float(r[0]) * 4.0:
			break
	var creatures: Node = movers.get_node_or_null("Creatures") if movers != null else null
	var reported: bool = creatures != null and creatures.attacks_reported()
	var targets := {}
	if reported:
		for i in group.units.size():
			var u := int(group.units[i])
			var t = creatures.attack_target(u)
			if t != null:
				targets[u] = t
	var mm_rid: MultiMesh = group.mm
	var nat := _ensure_native()
	if nat.has_method(&"anim_worm_states"):
		var told: Variant = world.get("machine_state") if worm_rise and world != null else null
		nat.anim_worm_states(told if told is Dictionary else {})
	group.customs = nat.anim_step_worms(group.keys, group.units, group.bases,
		group.drawn, group.customs, mm_rid, focus, float(ranges[1]), float(ranges[2]),
		_worm_override, delta, reported, targets, _wounds)
	for i in group.units.size():
		SoundNotes.worm(int(group.units[i]), group.customs[i].a, group.bases[i].origin)
