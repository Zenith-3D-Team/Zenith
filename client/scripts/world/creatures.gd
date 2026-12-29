extends Node3D
## Walking creatures (biters, spitters): drawn as one MultiMesh per model and pose, so a screen
## full of them stays cheap, and animated in the material's vertex shader (creature_models.gd).
##
## A walking creature is drawn from its record (mover_records.gd), which movers.gd writes when a
## new position of it arrives: its instance (in a layer of its model for its LIVE_CELL square) only
## says which record, and the shader (factorio_material_mover.gdshader) works out where it is, its
## facing, its gait's phase from the distance walked (one loop of legs per Factorio animation loop:
## distance_per_frame x 16 frames, so feet keep pace with the ground), the gait's strength from its
## speed and its bob. Nothing is done here for it per frame: ~450 biters walking at the owner's wall
## had cost 2-2.5 ms of script a frame. An instance is written only when it comes, goes or crosses
## into another square.
##
## Attacking and dying creatures are posed here every frame instead (their bites, spits and falls),
## each frame's poses appended after a layer's walkers; so are other players' characters (at rest:
## only the player's own avatar is posed, by character_pose.gd) and creatures whose model can't walk
## on the GPU, from their nodes, which movers.gd moves.
##
## Attacks come from the mod's `en` (units in range of their attack target, worms with a shooting
## target); with a mod too old to send it, one that stands still near the player's character
## counts as attacking. Biters rear into their family's `-attack` pose and back once per cooldown,
## over Factorio's 11 attack frames (the pose is frame 5, the top of the bite), spitters rise into
## theirs and settle over the 14 frames forward and back and spit (the acid stream itself is a
## stream entity, drawn with the projectiles). Both are drawn with the walking model, its legs
## blended into the pose's in the shader (creature_models.gd POSE_SLOTS) and its body turned here
## the way the pose's body moved, so nothing jumps between models. Where an enemy dies it falls the
## way its corpse lies over its corpse's dying time, its legs folding into the corpse's the same
## way, then that `-corpse` model (one of four, by the direction it faced), in the same pose, lies
## for Factorio's 15 minutes and sinks into the ground. Worms fall out of their holes the same way, Gleba's spawners slump, Nauvis's
## leave their corpse at once (`died_at`, from main.gd's `died`).
##
## Fights stay cheap to draw. A creature model is 7,000-9,000 triangles, and with every MultiMesh
## bounded by the whole map each creature and corpse anywhere was drawn in the view and in all four
## shadow splits (a 150-enemy wave in real 2.1.23: 1.7 million triangles a frame -> 7.2 million,
## staying so for the corpses' 15 minutes). The live ones are now bounded by where they are this
## frame; corpses, which don't move, lie in one MultiMesh per model per CORPSE_CELL square (16 tiles), rebuilt
## only when one comes, goes or sinks, so cells out of view (or out of a shadow split) cost nothing.
## Creature models get view LODs (model_lods.gd): the same vertices, so the shader's limbs still bend.

## Only emitted when changing a loaded pack changes a registered walker's stride.
signal stride_changed(unit: int, radians_per_tile: float)

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const CreatureModels := preload("res://scripts/world/creature_models.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const MoverShader := preload("res://shaders/factorio_material_mover.gdshader")
const MoverAlphaShader := preload("res://shaders/factorio_material_mover_alpha.gdshader")
const Wire := preload("res://scripts/util/wire.gd")
const Switches := preload("res://scripts/switches.gd")
const SoundNotes := preload("res://scripts/fx/sound_notes.gd")
const CorpseStumps := preload("res://scripts/world/corpse_stumps.gd")
const CorpsePictures := preload("res://scripts/world/corpse_pictures.gd")
const ToldRemains := preload("res://scripts/world/told_remains.gd")
const MomentHold := preload("res://scripts/world/moment_hold.gd")
const PuddleShader := preload("res://shaders/blood_puddle.gdshader")

## Tiles walked per loop of the run animation (Factorio's distance_per_frame x 16 frames).
const LOOP_DISTANCE := {
	"small-biter": 2.0, "medium-biter": 3.0, "big-biter": 4.8, "behemoth-biter": 5.1,
	"small-spitter": 0.64, "medium-spitter": 0.88, "big-spitter": 1.12, "behemoth-spitter": 1.34,
	"small-wriggler-pentapod": 2.625, "medium-wriggler-pentapod": 2.625, "big-wriggler-pentapod": 2.625,
	"small-wriggler-pentapod-premature": 2.625, "medium-wriggler-pentapod-premature": 2.625,
	"big-wriggler-pentapod-premature": 2.625,
}
const DEFAULT_LOOP := 2.0
## Loops per second while standing still but awake, so the legs never freeze mid-step.
const IDLE_LOOPS := 0.15
## Tiles from the character within which a still unit counts as attacking, without `en` (biters
## bite from next to it, spitters from range).
const ATTACK_RANGE := {"biter": 3.0, "spitter": 16.0}
## Attack cooldowns from Factorio's unit prototypes, in seconds (ticks / 60); each one varies by
## up to 15 % (cooldown_deviation).
const BITER_ATTACK_SECONDS := {
	"small-biter": 35.0 / 60.0, "medium-biter": 35.0 / 60.0,
	"big-biter": 35.0 / 60.0, "behemoth-biter": 50.0 / 60.0,
	"small-wriggler-pentapod": 26.0 / 60.0, "medium-wriggler-pentapod": 26.0 / 60.0,
	"big-wriggler-pentapod": 26.0 / 60.0, "small-wriggler-pentapod-premature": 26.0 / 60.0,
	"medium-wriggler-pentapod-premature": 26.0 / 60.0, "big-wriggler-pentapod-premature": 26.0 / 60.0,
}
## Gleba's wrigglers bite like biters, with their own strike (tools/models/creature_pose.py
## WRIGGLER_STRIKE): 19 frames at 0.48 a tick, rearing to the `-attack` pose at frame 3 with the
## front legs up and back on them by frame 12.
const WRIGGLER_STRIKE_SECONDS := 19.0 / 0.48 / 60.0
const WRIGGLER_STRIKE_TOP := 3.0 / 19.0
const WRIGGLER_STRIKE_BACK := 12.0 / 19.0
const SPITTER_ATTACK_SECONDS := 100.0 / 60.0
const COOLDOWN_DEVIATION := 0.15
## How long the attack animations run: the biter's 11 frames at 0.4 a tick; the spitter's 14
## frames forward-then-backward (27 steps) at 0.4.
const BITE_SECONDS := 11.0 / 0.4 / 60.0
const SPIT_SECONDS := 27.0 / 0.4 / 60.0
## The bite's top (the `-attack` pose, frame 5 of 11), as a share of the bite.
const BITE_TOP := 5.0 / 11.0
## The bite's last frames stand back in the walk's stance (frames 9 and 10 of 11).
const BITE_BACK := 9.0 / 11.0
## How far into its attack a spitter swaps to its `-attack` stance (and back at the end).
const SPIT_SWAP := 0.1
## An attack lapses when its unit hasn't been in `en` for this long (it comes every 10 ticks).
const ATTACK_HOLD := 0.5
const TURN_RATE := 10.0  # how fast an attacker turns to its target (1 / seconds)
const STILL_SPEED := 0.4  # tiles per second
const STILL_SECONDS := 0.25
## The corpses' dying animations (1 / dying_speed ticks, in seconds): the live model collapses.
const DYING_SECONDS := {
	"small-biter": 0.93, "medium-biter": 1.06, "big-biter": 1.19, "behemoth-biter": 1.25,
	"small-spitter": 0.89, "medium-spitter": 1.01, "big-spitter": 1.13, "behemoth-spitter": 1.18,
	# Gleba's: their corpses' dying_speed 0.015.
	"gleba-spawner": 1.11, "gleba-spawner-small": 1.11,
	"small-wriggler-pentapod": 1.11, "medium-wriggler-pentapod": 1.11, "big-wriggler-pentapod": 1.11,
	"small-wriggler-pentapod-premature": 1.11, "medium-wriggler-pentapod-premature": 1.11,
	"big-wriggler-pentapod-premature": 1.11,
	# Worms' corpses: dying_speed 0.01; the worm falls out of its hole.
	"small-worm-turret": 1.67, "medium-worm-turret": 1.67, "big-worm-turret": 1.67, "behemoth-worm-turret": 1.67,
}
const DEFAULT_DYING := 1.0
## How each corpse model lies compared with its live model (tools/models/creature_pose.py): the
## body's middle at rest ("at") and fallen ("to"), the turn and the scale. The dying animation
## turns the live model that way, so the corpse that replaces it lies where it fell.
const POSES_PATH := "res://data/creature_poses.json"
## Factorio's corpses stay 54,000 ticks (time_before_removed), then this sinks them; a wriggler's
## 3,600.
const CORPSE_SECONDS := 900.0
const WRIGGLER_CORPSE_SECONDS := 60.0
const CORPSE_SINK := 5.0
const MAX_CORPSES := 300
## Corpses are drawn per square cell this many tiles wide (see the top).
const CORPSE_CELL := 16.0
## Biter and spitter corpses lie in a puddle (the corpse's ground_patch): Factorio's sheet of 4
## variations, tinted as the prototype does, drawn at the big tier's 0.5 scale times the tier's.
const PUDDLE_FILE := "base/graphics/entity/biter/blood-puddle-var-main.png"
const PUDDLE_VARIATIONS := 4
const PUDDLE_TINT := Color(0.54, 0.09, 0.54, 1.0)
const PUDDLE_SCALE := 0.5
const PUDDLE_HEIGHT := 0.015
## Seconds after its death that a creature's puddle is gone (ground_patch_fade_out_start 3000 ticks + duration 1200).
const PUDDLE_SECONDS := 70.0
## How near a corpse the bridge told of (told_remains.gd) one the client laid itself must lie to be the same (it falls
## where it was drawn, a step behind the game).
const SAME_CORPSE := 2.5
## A death an add-on drew itself (a ragdoll) is the same corpse within this many tiles.
const SAME_HANDLED := 6.0
const MAX_HANDLED := 64  # kept for each CORPSE_CELL square
## Seconds between two corpse models asked for ahead of the first death (_ask_ahead).
const AHEAD_EVERY := 0.2


class Creature:
	var name := ""
	var unit := 0
	var node: Node3D
	var last := Vector3.ZERO
	var speed := 0.0
	var phase := 0.0
	var still := 0.0
	var lunge := 0.0  # seconds into the current attack cycle
	var cycle := 1.0  # this cycle's cooldown, in seconds
	var yaw := 0.0
	var attacking := false
	## What it was last drawn as (its model and instance data), reused on frames it is skipped
	## (far from the focus: see FAR_EVERY), and the seconds skipped since.
	var drawn_model := ""
	var drawn := PackedFloat32Array()
	var drawn_at := Vector3.ZERO
	var skipped := 0.0
	## Its record (mover_records.gd) when it walks on the GPU, else -1 (drawn from its node here).
	var slot := -1
	## The layer its walking instance is in and its index there, or null while it is posed here.
	var walker: Layer
	var index := -1
	var at := Vector3.ZERO  # its newest position (placed)
	var attack_model := ""  # name + "-attack", made once


## Live creatures of one model in one LIVE_CELL square: the walkers' instances (kept, written when
## one comes, goes or moves in from another square), then this frame's posed ones.
class Layer:
	var mmi: MultiMeshInstance3D
	var model := ""
	var cell := Vector2i.ZERO
	var mover := false  # its mesh is the model's copy with the mover shader
	var walkers: Array[Creature] = []
	var slots := PackedInt32Array()  # cached c.slot for walkers, kept in sync on _walk/_unwalk/clear
	var buffer := PackedFloat32Array()  # the walkers' instances, as many as the MultiMesh holds
	var posed := PackedFloat32Array()  # this frame's
	var low := Vector3.INF  # the posed ones' origins' bounds this frame
	var high := -Vector3.INF
	var dirty := false
	var shown := 0
	var idle_since := 0.0  # when it was left empty
	var box := AABB()
	var cast := -1
	var lods := false  # its mesh is the copy with view LODs (nothing more to swap)
	var still := false  # walkers only, nothing changed: _flush looks at it again when the focus moves
	var mv_settle := 0


## One death the client drew, from its fall until its corpse is gone, for told_remains.gd to know it by.
class Body:
	var claimed := false  # it is one the bridge told of
	var gone := false  # dropped before its time (MAX_CORPSES): the bridge's is laid instead


class Corpse:
	var model := ""
	var xform := Transform3D.IDENTITY
	var born := 0.0  # _clock when it lay down
	var life := CORPSE_SECONDS  # how long it lies before it sinks
	var puddle := -1  # its blood puddle's variation, or -1 for none
	var size := 1.0
	var cell := Vector2i.ZERO
	var fell := -1.0  # _clock when it died, for its puddle's coming and going; -1: the puddle only lies there
	var name := ""  # the creature's prototype, for the same one in the bridge's list
	var body: Body  # null for one the bridge told of


## The corpses in one CORPSE_CELL square and what draws them.
class CorpseCell:
	var corpses: Array[Corpse] = []
	var dirty := true
	var sinking := false  # some are sinking: rebuilt every frame until they are gone
	var layers := {}  # model name -> MultiMeshInstance3D
	var puddles: Array[MultiMeshInstance3D] = []  # one per puddle variation, made with the first puddle
	## What was last written to its MultiMeshes (model name -> instances; per puddle variation), and
	## corpses come since: a corpse is added to them instead of the cell being built again (a wall
	## under attack piles a hundred corpses in a cell, a new one every few frames).
	var buffers := {}
	var puddle_buffers: Array[PackedFloat32Array] = []
	var built := false
	var pending: Array[Corpse] = []


## A creature collapsing before its corpse lies down, drawn with its own model.
class Dying:
	var name := ""
	var xform := Transform3D.IDENTITY
	var phase := 0.0
	var age := 0.0
	var seconds := 1.0
	var heap := false  # a spawner: it slumps and spreads instead of rolling over
	var body := Body.new()
	var corpse := ""  # the corpse model it falls into (its tier's name + "-corpse" or a variant)


## The player's character, for the attack guess; found as the "Avatar" sibling when not set.
var target: Node3D
## mover_records.gd's state(slot) and the records themselves (movers.gd sets them): where a creature
## walking on the GPU is drawn now, for posing it here (it starts to attack, it dies).
var pose_source: Callable
var records: MoverRecords
## Where the focus was when _flush last looked at every layer (their shadows go by it).
var _flushed_at := Vector3.INF

var _creatures := {}  # unit -> Creature
## `--corpses=old`: no stumps and no corpses from before (hello `cx`), puddles that stay as long as the corpse.
static var old_corpses := Switches.value("--corpses") == "old"
var _told := ToldRemains.new()  # what `crp` told of
var _handled := {}  # CORPSE_CELL square -> [[name, place, _clock, Body], ...]: deaths an add-on drew (died hook), oldest first
var _ahead: Array[String] = []  # corpse models to ask for before the first of their kind dies
var _asked := {}  # creature names whose corpse models were put there
var _ahead_wait := 0.0
var _corpses: Array[Corpse] = []  # oldest first (MAX_CORPSES drops from the front)
var _cells := {}  # Vector2i -> CorpseCell
var _expiry_wait := 0.0
var _dying: Array[Dying] = []
var _attacks := {}  # unit -> [target Vector3, when it was last listed]
var _looks := {}  # another player's character unit -> its armour's look (set_looks)
var _mech_paint := {}  # unit -> linear player colour, from the same player list
var _clock := 0.0
## An `en` has come: the mod says who attacks (it sends none while nobody does), so nothing is
## guessed from then on, whatever the quiet between fights. Kept from game to game (one bridge).
var _en_seen := false
var _layers := {}  # model name -> {LIVE_CELL square: Layer}
var _posed := {}  # unit -> Creature: posed here every frame (attacking, characters, no GPU model)
var _mover_meshes := {}  # model name -> its copy with the mover shader, or null where it can't walk on the GPU
var _guess_wait := 0.0
var _missing := {}  # model names without a mesh
var _falls := {}  # corpse model -> {at, to, turn, scale} (POSES_PATH), loaded on first use
var _falls_loaded := false
var _fall_names := {}  # pose or corpse model -> its entry of _falls (or {}), looked up once
var _puddle_meshes: Array[PlaneMesh] = []  # one per variation, empty without an install
## prewarm(): 1 asked, 2 done. The first corpse cell made the renderer compile the puddles'
## pipelines and stall 300-600 ms mid-fight; a hidden corpse drawn under the ground before the
## fight makes them while nothing is going on.
var _warm := 0
const WARM_MODEL := "small-biter-corpse"
var _puddle_task := -1  # loading the puddles' sheet on a worker thread; -2 once done
var _puddle_images: Array = []  # what that task made, one per variation
var _mv_active := false
## `--mv-skip-idle=off`: always re-write and re-upload walker layers under FSR 2.2 / TAA.
static var mv_skip_idle := Switches.on("--mv-skip-idle")
## --mm-bounds=engine: the MultiMesh's own box left unset, as before; Godot then works its bounds out over
## every instance of its capacity at each buffer upload (perf-render R6). The node's box culls either way.
static var mm_own_bounds := not Switches.has("--mm-bounds=engine")
var mv_uploads := 0
## Optional hook called when a creature dies (addon_host.gd / api.creatures.died):
## receives mutable Dictionary {unit, name, pos, yaw, vel, scale, phase, cause_pos, damage_type, dmg, src, handled}.
## If a listener sets info["handled"] = true, _collapse and the default corpse are skipped.
var on_died_hook := Callable()
var _bled := {}  # units whose death an add-on drew with blood of its own
var _pending_death := {}  # unit -> [cause_pos: Variant, damage_type: String, dmg: int, src: String]
var _anim_enabled := false
var _overrides := {}  # unit -> Dictionary {pitch, roll, yaw_offset, offset, gait_mul, bite_mul, until}
var _wounds := {}  # unit -> float (packed negative INSTANCE_CUSTOM.b; absent/0 when healthy)
var _model_gen := -1
var _source_meshes := {}  # model name -> Mesh last seen from ModelLibrary.mesh_for
var _strides := LOOP_DISTANCE.duplicate()  # resolved once per model, shared by GPU and posed walks


func clear() -> void:
	for c: Creature in _creatures.values():
		c.walker = null
	for cells: Dictionary in _layers.values():
		for layer: Layer in cells.values():
			layer.walkers.clear()
			layer.slots.clear()
			layer.dirty = true
	_creatures.clear()
	_posed.clear()
	_corpses.clear()
	_told.clear()
	_handled.clear()
	_bled.clear()
	for cell: CorpseCell in _cells.values():
		_free_cell(cell)
	_cells.clear()
	_dying.clear()
	_attacks.clear()
	_pending_death.clear()
	_overrides.clear()
	_wounds.clear()
	_mv_active = false


func count() -> int:
	return _creatures.size()


func corpse_count() -> int:
	return _corpses.size() + _told.drawn + _dying.size()


## Draws prototype `name` until removed: walking from record `slot` on the GPU (movers.gd writes it;
## gait() said it can), or with slot -1 at `node` (kept up to date by movers.gd), posed here.
func add(unit: int, name: String, node: Node3D, slot := -1) -> void:
	if slot < 0 and not _source_meshes.has(name) and ModelLibrary.ready(name):
		_bind_source(name, ModelLibrary.mesh_for(name))
	var c := Creature.new()
	c.name = name
	c.unit = unit
	c.node = node
	c.last = node.position
	c.phase = randf() * TAU
	_ask_ahead(name)
	c.slot = slot
	c.at = node.position
	_creatures[unit] = c
	if slot >= 0 and not _wounds.has(unit):
		_walk(c)
	else:
		_posed[unit] = c


## For a prototype that can walk on the GPU: Vector2(radians of its gait a tile walked, its bob's
## scale), for its record; Vector2.ZERO when it can't (it is posed here from its node instead).
func gait(name: String) -> Vector2:
	if _mover_mesh(name) == null:
		return Vector2.ZERO
	return Vector2(TAU / float(_strides.get(name, DEFAULT_LOOP)), _scale_of(name))


## A walking creature's newest position (movers.gd, as its record is written): its instance moves to
## the layer of its new square when it crosses into one.
func placed(unit: int, at: Vector3) -> void:
	var c: Creature = _creatures.get(unit)
	if c == null:
		return
	c.at = at
	if c.walker != null:
		if _cell_of(at) != c.walker.cell:
			_unwalk(c)
			_walk(c)
		else:
			c.walker.still = false
			c.walker.mv_settle = maxi(c.walker.mv_settle, 2)


static func _cell_of(at: Vector3) -> Vector2i:
	return Vector2i(floori(at.x / LIVE_CELL), floori(at.z / LIVE_CELL))


## Puts a GPU creature's walking instance in its layer (it is drawn from its record from now on).
func _walk(c: Creature) -> void:
	_posed.erase(c.unit)
	c.attacking = false
	var layer := _layer(c.name, _cell_of(c.at))
	if layer == null:
		_posed[c.unit] = c  # its model isn't made yet: tried again from _process
		return
	if not layer.mover:
		_use_mover_mesh(layer)
	c.walker = layer
	c.index = layer.walkers.size()
	layer.walkers.append(c)
	layer.slots.push_back(c.slot)
	_ensure(layer, layer.walkers.size())
	var b := layer.buffer
	var o := c.index * 16
	var centre := (Vector2(layer.cell) + Vector2(0.5, 0.5)) * LIVE_CELL
	# A plain transform at the square's middle; the record (slot + 1 in b) says the rest.
	b[o] = 1.0
	b[o + 1] = 0.0
	b[o + 2] = 0.0
	b[o + 3] = centre.x
	b[o + 4] = 0.0
	b[o + 5] = 1.0
	b[o + 6] = 0.0
	b[o + 7] = 0.0
	b[o + 8] = 0.0
	b[o + 9] = 0.0
	b[o + 10] = 1.0
	b[o + 11] = centre.y
	b[o + 12] = 0.0
	b[o + 13] = 0.0
	b[o + 14] = float(c.slot + 1)
	b[o + 15] = 1.0
	layer.dirty = true
	layer.mv_settle = maxi(layer.mv_settle, 1)


## Takes a creature's walking instance out of its layer (the last one moves into its place).
func _unwalk(c: Creature) -> void:
	var layer := c.walker
	if layer == null:
		return
	var last := layer.walkers.size() - 1
	if c.index != last:
		var other: Creature = layer.walkers[last]
		layer.walkers[c.index] = other
		other.index = c.index
		layer.slots[c.index] = other.slot
		var b := layer.buffer
		for k in 16:
			b[c.index * 16 + k] = b[last * 16 + k]
	layer.walkers.resize(last)
	layer.slots.resize(last)
	layer.dirty = true
	layer.mv_settle = maxi(layer.mv_settle, 1)
	c.walker = null
	c.index = -1


## A GPU creature starts to be posed here (it attacks): from where its record draws it now.
func _pose(c: Creature) -> void:
	var prev_slot := c.slot
	_unwalk(c)
	var xf := _pose_now(c)
	c.last = xf.origin
	c.yaw = xf.basis.get_euler().y
	if prev_slot >= 0 and records != null:
		var st: Dictionary = records.state(prev_slot)
		c.speed = maxf(float(st.get("speed", 0.0)), float(st.get("average", 0.0)))
	else:
		c.speed = 0.0
	_posed[c.unit] = c


## Where a creature is drawn now: from its record for one walking on the GPU, else its node.
func _pose_now(c: Creature) -> Transform3D:
	if c.slot >= 0 and records != null:
		return Transform3D(Basis(Vector3.UP, records.yaw_at(c.slot, records.tick)), records.position(c.slot))
	return c.node.transform


## Marks `mesh`'s materials to be lifted whole onto the hills by the ground under the model's origin
## (factorio_material.gdshaderinc ground_rigid), as a mover is, so it doesn't bend over a cliff's step.
## Its view LODs share these materials. Only a mover's own model: buildings keep the lift per vertex.
static func mark_rigid(mesh: Mesh) -> void:
	if mesh == null:
		return
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m != null:
			m.set_shader_parameter("ground_rigid", true)


## The model's copy whose materials use the mover shader (its walkers drawn from their records), made
## once; null where it can't walk on the GPU (no mesh, not a walking rig, a material of another kind).
## Built from the CPU arrays and copied materials (nothing read back from the RenderingServer).
func _mover_mesh(model: String) -> ArrayMesh:
	if _mover_meshes.has(model):
		return _mover_meshes[model]
	if not pose_source.is_valid() or not ModelLibrary.ready(model):
		return null
	var mesh := ModelLibrary.mesh_for(model) as ArrayMesh
	_bind_source(model, mesh)
	var base := CreatureModels.base_model(model)
	var out: ArrayMesh = null
	if mesh != null and CreatureModels.rig(model if base == "" else base).get("mode", "") == "walk":
		out = ArrayMesh.new()
		var kept: Array = []
		for i in mesh.get_surface_count():
			var material := mesh.surface_get_material(i) as ShaderMaterial
			var alpha := material != null and material.shader == ModelLibrary.FactorioAlphaShader
			if material == null or not (alpha or OpaqueFade.base_of(material.shader) == ModelLibrary.FactorioShader) \
					or mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
				out = null
				break
			# The source's own CPU copy where it has one (nothing here changes it), else a copy.
			var arrays: Array = (mesh.get_meta(ModelLods.ARRAYS_META) as Array)[i] if mesh.has_meta(ModelLods.ARRAYS_META) \
				else ModelLods.arrays_of(mesh, i)
			kept.append(arrays)
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, mesh.surface_get_format(i) & ModelLods.CUSTOM_FORMATS)
			var copy := ModelLods.copy_material(material)
			copy.shader = MoverAlphaShader if alpha else OpaqueFade.opaque(MoverShader)  # (nothing fades a mover)
			out.surface_set_material(i, copy)
			out.surface_set_name(i, mesh.surface_get_name(i))
		if out != null:
			out.set_meta(ModelLods.ARRAYS_META, kept)
			out.resource_name = mesh.resource_name
	_mover_meshes[model] = out
	return out


func _use_mover_mesh(layer: Layer) -> void:
	var mesh := _mover_mesh(layer.model)
	if mesh == null:
		return
	layer.mover = true
	ModelLods.request_view_lods(mesh)
	var lods := ModelLods.lod_copy(mesh)
	layer.mmi.multimesh.mesh = lods if lods != null else mesh
	layer.lods = lods != null
	layer.still = false


## Other players' characters by unit -> the model of their armour's look (avatar.gd look_for),
## from `pl`; kept apart from the creatures, which may come before or after it.
func set_looks(looks: Dictionary, mech_paint: Dictionary = {}) -> void:
	_looks = looks
	_mech_paint = mech_paint


## The model unit is drawn with.
func look_of(unit: int) -> String:
	var c: Creature = _creatures.get(unit)
	var name := c.name if c != null else ""
	var model := str(_looks.get(unit, ""))
	return model if model != "" and _has_model(model) else name


## `en`: who is attacking, and where its target is.
func handle_attacks(msg: Dictionary) -> void:
	var l = msg.get("l")
	if not l is Array:
		return
	_en_seen = true
	for i in range(0, l.size() - 2, 3):
		var unit := int(l[i])
		if attack_target(unit) == null and _creatures.has(unit):
			SoundNotes.mover(unit, "wc", (_creatures[unit] as Creature).at, "Enemies")
		_attacks[unit] = [Vector3(float(l[i + 1]) / 256.0, 0.0, float(l[i + 2]) / 256.0), _clock]
		var c: Creature = _creatures.get(unit)
		if c != null and c.walker != null:
			_pose(c)  # posed here while it attacks


## The position a unit (or worm) is attacking, or null; anim.gd asks for worms.
func attack_target(unit: int) -> Variant:
	var a = _attacks.get(unit)
	if a == null or _clock - float(a[1]) > ATTACK_HOLD:
		return null
	return a[0]


## True once the mod has sent an `en` (attacks aren't guessed then).
func attacks_reported() -> bool:
	return _en_seen


## Stores cause_pos, damage_type, dmg, and src from `died` right before movers.remove(unit) calls remove(unit, true).
func set_pending_death(unit: int, cause_pos: Variant, damage_type: String, dmg := 0, src := "") -> void:
	_pending_death[unit] = [cause_pos, damage_type, dmg, src]


func clear_pending_death(unit: int) -> void:
	_pending_death.erase(unit)


## Prototype name of a live creature `unit`, or "".
func name_of(unit: int) -> String:
	var c: Creature = _creatures.get(unit)
	return c.name if c != null else ""


## Places a Factorio blood puddle decal at `pos` (without a corpse mesh).
func add_blood_puddle(pos: Vector3, scale := 1.0) -> void:
	_add_corpse("", Transform3D(Basis.IDENTITY, Vector3(pos.x, 0.0, pos.z)), randi() % PUDDLE_VARIATIONS, maxf(scale, 0.05), CORPSE_SECONDS)


## Enables or disables live per-unit animation overrides (api.creatures.set_anim_enabled).
## When disabled, GPU walkers stay 100% on the GPU path with zero per-frame CPU overhead.
func set_anim_enabled(on: bool) -> void:
	_anim_enabled = on
	if not on:
		_overrides.clear()


## Sets live visual wound state (blood 0..1, hits 0..8) for `unit`, promoting wounded units out of
## GPU-walker mode cleanly while wounded so the shader receives packed INSTANCE_CUSTOM.b.
## Pass blood <= 0 and hits <= 0 to clear.
func set_unit_wounds(unit: int, blood: float, hits: int) -> void:
	var b := clampf(blood, 0.0, 1.0)
	var h := clampi(hits, 0, 8)
	var c: Creature = _creatures.get(unit)
	if b <= 0.001 and h <= 0:
		_wounds.erase(unit)
		if c != null:
			c.drawn = PackedFloat32Array()
		return
	_wounds[unit] = -(1.0 + float(h) * 2.0 + b)
	if c != null:
		c.drawn = PackedFloat32Array()
		if c.walker != null:
			_pose(c)


## Clears all live per-unit wound states so non-attacking units return to the GPU-walker path.
func clear_wounds() -> void:
	if _wounds.is_empty():
		return
	for unit in _wounds.keys():
		var c: Creature = _creatures.get(unit)
		if c != null:
			c.drawn = PackedFloat32Array()
	_wounds.clear()


## Sets a temporary live override for `unit` (pitch, roll, yaw_offset, offset, gait_mul, bite_mul, ttl).
func set_unit_override(unit: int, data: Dictionary) -> void:
	if data.is_empty():
		_overrides.erase(unit)
		return
	var raw_off: Variant = data.get("offset", Vector3.ZERO)
	var offset: Vector3 = raw_off if raw_off is Vector3 else Vector3.ZERO
	_overrides[unit] = {
		"pitch": float(data.get("pitch", 0.0)),
		"roll": float(data.get("roll", 0.0)),
		"yaw_offset": float(data.get("yaw_offset", 0.0)),
		"offset": offset,
		"gait_mul": maxf(float(data.get("gait_mul", 1.0)), 0.0),
		"bite_mul": maxf(float(data.get("bite_mul", 1.0)), 0.0),
		"until": _clock + maxf(float(data.get("ttl", 0.25)), 0.01),
	}
	if _anim_enabled:
		var c: Creature = _creatures.get(unit)
		if c != null and c.walker != null:
			_pose(c)


## Lists live creatures whose prototype name contains `prefix` (or all when `prefix == ""`).
func list_live(prefix := "") -> Array:
	var out: Array = []
	for c: Creature in _creatures.values():
		if prefix != "" and not c.name.contains(prefix):
			continue
		var pos := Vector3.ZERO
		var yw := 0.0
		var spd := 0.0
		if c.slot >= 0 and c.walker != null and records != null:
			var st: Dictionary = records.state(c.slot)
			pos = st["pos"]
			yw = float(st["yaw"])
			spd = float(st["speed"])
		else:
			var xf := _pose_now(c)
			pos = xf.origin
			yw = c.yaw if c.attacking else xf.basis.get_euler().y
			spd = c.speed
		out.append({
			"unit": c.unit,
			"name": c.name,
			"pos": pos,
			"yaw": yw,
			"speed": spd,
			"attacking": c.attacking,
			"scale": _scale_of(c.name),
		})
	return out


## `died`: it collapses where it was, then leaves its corpse.
func remove(unit: int, died := false, cause_pos: Variant = null, damage_type := "", dmg := 0, src := "") -> void:
	var c: Creature = _creatures.get(unit)
	if c == null:
		_wounds.erase(unit)
		return
	_creatures.erase(unit)
	_posed.erase(unit)
	_attacks.erase(unit)
	_overrides.erase(unit)
	_wounds.erase(unit)
	if died and _pending_death.has(unit):
		var pd: Array = _pending_death[unit]
		_pending_death.erase(unit)
		if cause_pos == null:
			cause_pos = pd[0]
		if damage_type == "":
			damage_type = str(pd[1])
		if dmg == 0 and pd.size() > 2:
			dmg = int(pd[2])
		if src == "" and pd.size() > 3:
			src = str(pd[3])
	var xform := _pose_now(c)
	var yw := c.yaw if c.attacking else xform.basis.get_euler().y
	var vel := Vector3(-sin(yw), 0.0, -cos(yw)) * c.speed
	var ph := c.phase
	if c.slot >= 0 and records != null:
		var st: Dictionary = records.state(c.slot)
		var spd := maxf(float(st.get("speed", 0.0)), maxf(float(st.get("average", 0.0)), c.speed))
		if not c.attacking:
			yw = float(st.get("yaw", yw))
		vel = Vector3(-sin(yw), 0.0, -cos(yw)) * spd
		var k: Vector4 = st.get("kind", Vector4.ZERO)
		if k.y > 0.0:
			ph = fposmod(k.x + k.y * float(st.get("walked", 0.0)), TAU)
	_unwalk(c)
	if died and on_died_hook.is_valid():
		var info := {
			"unit": unit,
			"name": c.name,
			"pos": xform.origin,
			"yaw": yw,
			"vel": vel,
			"scale": _scale_of(c.name),
			"phase": ph,
			"cause_pos": cause_pos,
			"damage_type": damage_type,
			"dmg": dmg,
			"src": src,
			"handled": false,
		}
		on_died_hook.call(info)
		if _taken_by_addon(info, c.name, xform.origin):
			return
	if died and _has_or_comes(c.name + "-corpse"):
		var d := Dying.new()
		d.name = c.name
		d.xform = xform
		if c.attacking:
			d.xform.basis = Basis(Vector3.UP, c.yaw)
		d.phase = c.phase
		_pick_corpse(d)
		d.seconds = float(DYING_SECONDS.get(c.name, DEFAULT_DYING))
		_dying.append(d)


## An enemy that isn't drawn here died (a worm, a spawner): its corpse, if it has a model. Gleba's
## spawners first slump into it with their own model over their corpse's dying time.
func died_at(name: String, at: Vector3, cause_pos: Variant = null, damage_type := "", unit := 0, dmg := 0, src := "") -> void:
	if CreatureModels.walks(name) or not _has_or_comes(name + "-corpse"):
		return
	if on_died_hook.is_valid():
		var info := {
			"unit": unit,
			"name": name,
			"pos": at,
			"yaw": 0.0,
			"vel": Vector3.ZERO,
			"scale": _scale_of(name),
			"phase": 0.0,
			"cause_pos": cause_pos,
			"damage_type": damage_type,
			"dmg": dmg,
			"src": src,
			"handled": false,
		}
		on_died_hook.call(info)
		if _taken_by_addon(info, name, at):
			return
	if DYING_SECONDS.has(name) and _has_model(name):
		var d := Dying.new()
		d.name = name
		d.xform = Transform3D(Basis.IDENTITY, at)
		d.seconds = float(DYING_SECONDS[name])
		d.heap = fall_of(name).is_empty()  # a worm falls over as its corpse lies
		_dying.append(d)
		return
	_add_corpse(name + "-corpse", Transform3D(Basis.IDENTITY, at))
	_corpses[-1].name = name


## A spider-unit (Gleba strafer or stomper) died: fires `on_died_hook` with its live leg
## transforms and pending damage metadata before `movers.gd` frees its node.
func died_spider(unit: int, proto_name: String, pos: Vector3, yaw: float, vel: Vector3, parts: Array = []) -> void:
	var cause_pos: Variant = null
	var damage_type := ""
	var dmg := 0
	var src := ""
	if _pending_death.has(unit):
		var pd: Array = _pending_death[unit]
		_pending_death.erase(unit)
		cause_pos = pd[0]
		damage_type = str(pd[1])
		if pd.size() > 2:
			dmg = int(pd[2])
		if pd.size() > 3:
			src = str(pd[3])
	_wounds.erase(unit)
	if on_died_hook.is_valid():
		var info := {
			"unit": unit,
			"name": proto_name,
			"pos": pos,
			"yaw": yaw,
			"vel": vel,
			"scale": _scale_of(proto_name),
			"phase": 0.0,
			"cause_pos": cause_pos,
			"damage_type": damage_type,
			"dmg": dmg,
			"src": src,
			"parts": parts,
			"handled": false,
		}
		on_died_hook.call(info)
		_taken_by_addon(info, proto_name, pos)


func _add_corpse(model: String, xform: Transform3D, puddle := -1, size := 1.0, life := CORPSE_SECONDS) -> void:
	var corpse := Corpse.new()
	corpse.model = model
	corpse.life = life
	corpse.xform = xform
	corpse.puddle = puddle
	corpse.size = size
	corpse.born = _clock
	corpse.body = Body.new()
	_corpses.append(corpse)
	_lay(corpse)
	if _corpses.size() > MAX_CORPSES:
		var oldest: Corpse = _corpses.pop_front()
		oldest.body.gone = true
		_drop_corpse(oldest)


## Puts a corpse into its square, to be drawn.
func _lay(corpse: Corpse) -> void:
	var at := corpse.xform.origin
	corpse.cell = _corpse_square(at)
	var cell: CorpseCell = _cells.get(corpse.cell)
	if cell == null:
		cell = CorpseCell.new()
		_cells[corpse.cell] = cell
	cell.corpses.append(corpse)
	if cell.built and not cell.dirty:
		cell.pending.append(corpse)
	else:
		cell.dirty = true


func _drop_corpse(corpse: Corpse) -> void:
	var cell: CorpseCell = _cells.get(corpse.cell)
	if cell != null:
		cell.corpses.erase(corpse)
		cell.dirty = true


## The corpse models of a creature kind seen for the first time are asked for ahead, one every AHEAD_EVERY seconds: loaded
## at the first death, they came seconds after it.
func _ask_ahead(name: String) -> void:
	if _asked.has(name):
		return
	_asked[name] = true
	if not (name.contains("biter") or name.contains("spitter") or name.contains("wriggler")):
		return
	for variant in 4:
		_ahead.append(_corpse_variant(name, variant))


static func _corpse_variant(name: String, variant: int) -> String:
	return name + "-corpse" + ("" if variant == 0 else "-%d" % variant)


## What an add-on said of a death (api.creatures.died): whether it draws the body, noted, and whether the blood too.
func _taken_by_addon(info: Dictionary, name: String, at: Vector3) -> bool:
	var body := bool(info.get("handled", false))
	if bool(info.get("blood", body)):
		if _bled.size() > 1024:
			_bled.clear()  # (deaths fx.gd never heard of)
		_bled[int(info.get("unit", 0))] = true
	if body:
		_note_handled(name, at)
	return body


## Whether an add-on drew the blood of `unit`'s death; asked once a death (fx.gd).
func bled(unit: int) -> bool:
	return _bled.erase(unit)


func _note_handled(name: String, at: Vector3) -> void:
	var square := _corpse_square(at)
	var list: Array = _handled.get_or_add(square, [])
	list.append([name, at, _clock, Body.new()])
	while list.size() > MAX_HANDLED or _clock - float(list[0][2]) > CORPSE_SECONDS:
		list.pop_front()


static func _corpse_square(at: Vector3) -> Vector2i:
	return Vector2i(floori(at.x / CORPSE_CELL), floori(at.z / CORPSE_CELL))


## `crp`: what lies in a chunk, stumps and dead enemies ([corpse prototype, what died, x, y, direction, variation, ...]),
## in place of what the last one told.
func handle_remains(msg: Dictionary, protos) -> void:
	if old_corpses or protos == null:
		return
	_told.host = self
	_told.world = get_parent().get(&"world") if get_parent() != null else null
	_told.handle(msg, protos, target.position if target != null else Vector3.ZERO)


## One told corpse as it is laid, or null when nothing is drawn for its kind.
func _remains_of(proto: String, of: String, of_type: String, at: Vector3, dir: int) -> Corpse:
	var corpse := Corpse.new()
	corpse.name = of
	corpse.born = _clock
	corpse.life = ToldRemains.FOR_GOOD
	corpse.size = _scale_of(of)
	if of_type == "tree" or of_type == "plant":
		corpse.model = CorpseStumps.PREFIX + proto
		# (Its plain material isn't lifted over an add-on's hills in the shader, as the creatures' are.)
		at.y += GroundHeight.at(at.x, at.z)
		corpse.xform = Transform3D(Basis(Vector3.UP, float(posmod(hash(Vector2i(roundi(at.x * 8.0), roundi(at.z * 8.0))), 360)) / 360.0 * TAU), at)
		return corpse
	if CreatureModels.walks(of):
		corpse.model = _corpse_variant(of, posmod(dir, 4))
		corpse.xform = Transform3D(Basis(Vector3.UP, Wire.direction_yaw(dir)), at)
	else:
		corpse.model = of + "-corpse"
		corpse.xform = Transform3D(Basis.IDENTITY, at)
	if of.contains("wriggler"):
		corpse.life = WRIGGLER_CORPSE_SECONDS
	return corpse if _has_or_comes(of + "-corpse") else null


## What a creature is drawn as, to tell its corpse by: several can leave the same one (a premature wriggler the grown
## one's), and the bridge names only the first of them.
static func _kind(name: String) -> String:
	return str(CreatureModels.ALIASES.get(name, name))


## (For told_remains.gd) Takes away the corpse the client laid itself, or lets fall, that `body` is of; none for one an
## add-on drew.
func _drop_own(body: Body) -> void:
	for i in _corpses.size():
		if _corpses[i].body == body:
			_drop_corpse(_corpses[i])
			_corpses.remove_at(i)
			return
	for i in _dying.size():
		if _dying[i].body == body:
			_dying.remove_at(i)
			return


## (For told_remains.gd: this script's own classes aren't to be had from there.)
func _new_body() -> Body:
	return Body.new()


## The Body of the nearest corpse of that kind the client laid itself there, lets fall there now, or an add-on drew,
## that no other told one is; null without. Only the squares round the place are looked at.
func _own_body(name: String, at: Vector3) -> Body:
	var kind := _kind(name)
	var best: Body = null
	var near := SAME_CORPSE * SAME_CORPSE
	for square in _squares_round(at, SAME_CORPSE):
		var cell: CorpseCell = _cells.get(square)
		if cell == null:
			continue
		for other in cell.corpses:
			if _kind(other.name) != kind or other.body == null or other.body.claimed:
				continue
			var d := _flat_distance(other.xform.origin, at)
			if d < near:
				best = other.body
				near = d
	for d in _dying:
		if _kind(d.name) == kind and not d.body.claimed and _flat_distance(d.xform.origin, at) < near:
			best = d.body
			near = _flat_distance(d.xform.origin, at)
	if best != null or _handled.is_empty():
		return best
	near = SAME_HANDLED * SAME_HANDLED
	for square in _squares_round(at, SAME_HANDLED):
		for entry: Array in _handled.get(square, []):
			var body: Body = entry[3]
			if _kind(str(entry[0])) != kind or body.claimed or _clock - float(entry[2]) > CORPSE_SECONDS:
				continue
			var away := _flat_distance(entry[1], at)
			if away < near:
				best = body
				near = away
	return best


static func _flat_distance(a: Vector3, b: Vector3) -> float:
	return (a.x - b.x) * (a.x - b.x) + (a.z - b.z) * (a.z - b.z)


static func _squares_round(at: Vector3, r: float) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var low := _corpse_square(at - Vector3(r, 0.0, r))
	var high := _corpse_square(at + Vector3(r, 0.0, r))
	for y in range(low.y, high.y + 1):
		for x in range(low.x, high.x + 1):
			out.append(Vector2i(x, y))
	return out


## The last frame's _process time, microseconds, its parts (posed: attacking and other creatures
## posed here; dying; corpses; layers: the live layers' uploads), and how many were attacking
## (--stutter-probe).
var process_usec := 0
var parts_usec := {}
var attacking := 0

## Live creatures are drawn per model per LIVE_CELL-tile square: each square's layer takes its own
## level of detail from its distance and is culled on its own, and squares further than
## LIVE_SHADOW_RANGE from the focus cast no shadow. One layer per model for a whole wave took one
## LOD for all and cast every creature into all four shadow splits (owner's save, ~450 biters at a
## wall: 15-17 ms of GPU a frame). A square's layer left empty LIVE_IDLE seconds is freed.
const LIVE_CELL := 32.0
const LIVE_SHADOW_RANGE := 48.0
const LIVE_IDLE := 10.0
## Tiles the focus moves before every live layer's shadow casting is looked at again.
const LIVE_MOVED := 8.0
## Live layers _flush looked at in the last frame (--stutter-probe).
var layers_seen := 0
var _idle_sweep_at := 0.0
## Creatures posed here further than these from the focus are worked out every second and every
## third frame and drawn as they were in between (movers.gd moves those it moves as often).
const NEAR_EVERY := 40.0
const FAR_EVERY := 80.0
var _stepping: Creature  # the creature _step is pushing, so _push can keep what it drew


## Turrets or enemies are about: get the corpses' and puddles' drawing ready (see _warm).
func prewarm() -> void:
	if _warm == 0:
		_warm = 1


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	# (The Esc menu's pause, a screenshot: nobody moves, falls or sinks; models and what lies there still come in.)
	var step := 0.0 if MomentHold.on else delta
	_clock += step
	if _model_gen != ModelLibrary.generation:
		_refresh_models()
	if _warm == 1 and target != null and not _poll_puddles() and ModelLibrary.ready(WARM_MODEL):
		_warm = 2
		# Under the ground below the focus (in view, hidden by the terrain), sinking out of the
		# list within a few seconds.
		_add_corpse(WARM_MODEL, Transform3D(Basis.IDENTITY, Vector3(target.position.x, -8.0, target.position.z)), 0)
		_corpses[-1].born = _clock - CORPSE_SECONDS - CORPSE_SINK + 4.0
		_corpses.push_front(_corpses.pop_back())  # the oldest: the first to go
	if not _ahead.is_empty():
		_ahead_wait -= delta
		if _ahead_wait <= 0.0:
			_ahead_wait = AHEAD_EVERY
			_has_model(_ahead.pop_front())
	if target == null and get_parent() != null and get_parent().get_parent() != null:
		target = get_parent().get_parent().get_node_or_null("Avatar")
	var focus: Vector3 = target.position if target != null else Vector3.ZERO
	var reported := attacks_reported()
	var frame := Engine.get_process_frames()
	attacking = 0
	var walking: Array[Creature] = []
	var t1 := Time.get_ticks_usec()
	for c: Creature in _posed.values():
		if not c.node.visible:
			continue
		if c.attacking:
			attacking += 1
		if not c.drawn.is_empty() and c.drawn_model != "":
			var away := Vector2(c.drawn_at.x - focus.x, c.drawn_at.z - focus.z).length_squared()
			var every := 3 if away > FAR_EVERY * FAR_EVERY else (2 if away > NEAR_EVERY * NEAR_EVERY else 1)
			if every > 1 and (frame + c.unit) % every != 0:
				c.skipped += step
				_push_drawn(c)
				continue
		_stepping = c
		if _step(c, step + c.skipped, focus, reported):
			walking.append(c)
		_stepping = null
		c.skipped = 0.0
	for c in walking:
		c.drawn = PackedFloat32Array()
		_walk(c)
	if not reported:
		_guess_attacks(step, focus)
	var t2 := Time.get_ticks_usec()
	for i in range(_dying.size() - 1, -1, -1):
		var d := _dying[i]
		d.age += step
		if d.age >= d.seconds:
			_dying.remove_at(i)
			# A wriggler's corpse has a puddle of its own in Factorio (not drawn here), not Nauvis's blood.
			var wriggler := d.name.contains("wriggler")
			var puddle := randi() % PUDDLE_VARIATIONS if CreatureModels.walks(d.name) and not wriggler else -1
			_add_corpse(d.corpse if d.corpse != "" else d.name + "-corpse", d.xform, puddle, _scale_of(d.name),
				WRIGGLER_CORPSE_SECONDS if wriggler else CORPSE_SECONDS)
			var laid := _corpses[-1]
			laid.name = d.name
			laid.body = d.body
			if not old_corpses:
				laid.fell = laid.born - d.seconds
			continue
		_push(d.name, _collapse(d), d.phase, 0.0, _pose_code(d.corpse, _fall_amount(d)))
	var t3 := Time.get_ticks_usec()
	_told.tick(delta, focus)
	_age_corpses(step)
	for mesh in _puddle_meshes:
		(mesh.material as ShaderMaterial).set_shader_parameter("clock", _clock)
	if not _attacks.is_empty() and Engine.get_process_frames() % 60 == 0:
		for unit in _attacks.keys():
			if _clock - float(_attacks[unit][1]) > ATTACK_HOLD:
				_attacks.erase(unit)
	if not _overrides.is_empty() and Engine.get_process_frames() % 60 == 0:
		for unit in _overrides.keys():
			if _clock > float((_overrides[unit] as Dictionary)["until"]):
				_overrides.erase(unit)
	var t4 := Time.get_ticks_usec()
	_flush(focus, delta)
	process_usec = Time.get_ticks_usec() - t0
	parts_usec = {"posed": t2 - t1, "dying": t3 - t2, "corpses": t4 - t3, "layers": process_usec - (t4 - t0)}


## Once a second corpses past their time go; cells with corpses sinking redraw every frame.
func _age_corpses(delta: float) -> void:
	_expiry_wait -= delta
	if _expiry_wait <= 0.0:
		_expiry_wait = 1.0
		while not _corpses.is_empty() and _clock - _corpses[0].born > _corpses[0].life + CORPSE_SINK:
			_drop_corpse(_corpses.pop_front())
		# Shorter-lived corpses (wrigglers') further back in the list.
		var gone: Array[Corpse] = []
		for corpse in _corpses:
			if corpse.life < CORPSE_SECONDS and _clock - corpse.born > corpse.life + CORPSE_SINK:
				gone.append(corpse)
		for corpse in gone:
			_corpses.erase(corpse)
			_drop_corpse(corpse)
		_told.age(_clock, CORPSE_SINK)
		for corpse in _corpses:
			if corpse.puddle >= 0 and corpse.fell >= 0.0 and _clock - corpse.fell > PUDDLE_SECONDS:
				corpse.puddle = -1  # dried up
				var cell: CorpseCell = _cells.get(corpse.cell)
				if cell != null:
					cell.dirty = true
		for cell: CorpseCell in _cells.values():
			cell.sinking = cell.corpses.any(func(c: Corpse) -> bool: return _clock - c.born > c.life)
			for mmi: MultiMeshInstance3D in cell.layers.values():
				_use_lods(mmi)
	for key in _cells.keys():
		var cell: CorpseCell = _cells[key]
		if not (cell.dirty or cell.sinking):
			if not cell.pending.is_empty():
				_append_cell(cell)
			continue
		if cell.corpses.is_empty():
			_free_cell(cell)
			_cells.erase(key)
			continue
		_build_cell(cell, key)


## A puddle's instance: its transform, then when its corpse fell and whether it fades (blood_puddle.gdshader).
func _append_puddle(b: PackedFloat32Array, corpse: Corpse, k: float) -> void:
	var at := corpse.xform.origin
	b.append_array([k, 0.0, 0.0, at.x, 0.0, 1.0, 0.0, _puddle_lift(at), 0.0, 0.0, k, at.z,
		corpse.fell, 1.0 if corpse.fell >= 0.0 else 0.0, 0.0, 0.0])


## Adds a cell's new corpses to what its MultiMeshes hold (as _build_cell would lay them), or
## leaves it to be built again when one needs a layer it doesn't have yet or isn't ready.
func _append_cell(cell: CorpseCell) -> void:
	var touched := {}
	var puddled := false
	for corpse in cell.pending:
		var puddle := corpse.puddle >= 0 and corpse.puddle < _puddle_meshes.size()
		var need_model := corpse.model != "" and (not _has_model(corpse.model) or not cell.layers.has(corpse.model) or not cell.buffers.has(corpse.model))
		if need_model or (puddle and cell.puddles.size() != _puddle_meshes.size()) or (corpse.puddle >= 0 and _poll_puddles()):
			cell.dirty = true
			cell.pending.clear()
			return
	for corpse in cell.pending:
		if corpse.model != "":
			_append_instance(cell.buffers[corpse.model], corpse.xform, 0.0, 0.0)
			touched[corpse.model] = true
		if corpse.puddle >= 0 and corpse.puddle < _puddle_meshes.size():
			_append_puddle(cell.puddle_buffers[corpse.puddle], corpse, corpse.size)
			puddled = true
	cell.pending.clear()
	for model in touched:
		_fill((cell.layers[model] as MultiMeshInstance3D).multimesh, cell.buffers[model], 16)
	if puddled:
		for v in cell.puddles.size():
			_fill(cell.puddles[v].multimesh, cell.puddle_buffers[v], 16)


## How high a corpse's puddle lies: a step apart by place, so overlapping puddles don't flicker
## against each other, over an add-on's hills (ground_height.gd). The corpse's model is lifted onto
## them in its shader, the puddle's plain material isn't, so its height is read here, as it is laid.
static func _puddle_lift(at: Vector3) -> float:
	return at.y + PUDDLE_HEIGHT + 0.0012 * posmod(hash(Vector2i(roundi(at.x * 4.0), roundi(at.z * 4.0))), 4) \
		+ GroundHeight.at(at.x, at.z)


## Writes one cell's corpses and puddles into its MultiMeshes.
func _build_cell(cell: CorpseCell, key: Vector2i) -> void:
	var puddles_coming := _poll_puddles()
	var by_model := {}
	var puddles: Array[PackedFloat32Array] = []
	puddles.resize(PUDDLE_VARIATIONS)
	var waiting := false
	for corpse: Corpse in cell.corpses:
		# A fall whose own model turned out not to be there lies as the family's first.
		if corpse.model.contains("-corpse-") and not _has_model(corpse.model) and _missing.has(corpse.model):
			corpse.model = corpse.model.get_slice("-corpse-", 0) + "-corpse"
		if corpse.puddle >= 0 and corpse.puddle < _puddle_meshes.size():
			var dry := clampf((_clock - corpse.born - corpse.life) / CORPSE_SINK, 0.0, 1.0)
			if dry < 1.0 and (corpse.model == "" or _has_model(corpse.model)):
				_append_puddle(puddles[corpse.puddle], corpse, corpse.size * (1.0 - dry))
	var nat := MoverRecords.native()
	if nat != null:
		var model_names: Array[String] = []
		var model_to_idx := {}
		var xf_arr: Array = []
		var born_arr := PackedFloat32Array()
		var life_arr := PackedFloat32Array()
		var midx_arr := PackedInt32Array()
		var pidx_arr := PackedInt32Array()
		var size_arr := PackedFloat32Array()
		var lift_arr := PackedFloat32Array()
		for corpse: Corpse in cell.corpses:
			var has_mesh := corpse.model != ""
			if has_mesh and not _has_model(corpse.model):
				waiting = waiting or not _missing.has(corpse.model)
				continue
			waiting = waiting or (puddles_coming and corpse.puddle >= 0)
			var mi := -1
			if has_mesh:
				var mv: Variant = model_to_idx.get(corpse.model)
				if mv == null:
					mi = model_names.size()
					model_names.append(corpse.model)
					model_to_idx[corpse.model] = mi
				else:
					mi = int(mv)
			xf_arr.append(corpse.xform)
			born_arr.push_back(corpse.born)
			life_arr.push_back(corpse.life)
			midx_arr.push_back(mi)
			pidx_arr.push_back(-1)  # (the puddles are worked out above: they carry their time)
			size_arr.push_back(corpse.size)
			lift_arr.push_back(0.0)
		if not xf_arr.is_empty():
			var packed: Array = nat.creature_pack_corpses_and_puddles(xf_arr, born_arr, life_arr, midx_arr, pidx_arr, size_arr, lift_arr, model_names.size(), PUDDLE_VARIATIONS, _clock, CORPSE_SINK)
			var mbufs: Array = packed[0]
			for mi in model_names.size():
				var mb: PackedFloat32Array = mbufs[mi]
				if not mb.is_empty():
					by_model[model_names[mi]] = mb
	else:
		for corpse: Corpse in cell.corpses:
			var has_mesh := corpse.model != ""
			if has_mesh and not _has_model(corpse.model):
				waiting = waiting or not _missing.has(corpse.model)
				continue
			waiting = waiting or (puddles_coming and corpse.puddle >= 0)
			var xf := corpse.xform
			var sink := clampf((_clock - corpse.born - corpse.life) / CORPSE_SINK, 0.0, 1.0)
			xf.origin.y -= sink * 0.6
			if has_mesh:
				if not by_model.has(corpse.model):
					by_model[corpse.model] = PackedFloat32Array()
				_append_instance(by_model[corpse.model], xf, 0.0, 0.0)
	cell.dirty = waiting  # a model still being made on a worker thread: built again next frame
	var bounds := AABB(Vector3(key.x * CORPSE_CELL - 4.0, -1.0, key.y * CORPSE_CELL - 4.0), Vector3(CORPSE_CELL + 8.0, 6.0, CORPSE_CELL + 8.0))
	for model in cell.layers:
		if not by_model.has(model):
			_fill((cell.layers[model] as MultiMeshInstance3D).multimesh, PackedFloat32Array(), 16)
	for model in by_model:
		var mmi: MultiMeshInstance3D = cell.layers.get(model)
		if mmi == null:
			mmi = _new_layer(model)
			mmi.custom_aabb = bounds
			if mm_own_bounds:
				mmi.multimesh.custom_aabb = bounds
			cell.layers[model] = mmi
		_fill(mmi.multimesh, by_model[model], 16)
	if cell.puddles.is_empty() and not _puddle_meshes.is_empty() and puddles.any(func(b: PackedFloat32Array) -> bool: return not b.is_empty()):
		for mesh in _puddle_meshes:
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = mesh
			var mmi := MultiMeshInstance3D.new()
			mmi.multimesh = mm
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.custom_aabb = bounds
			if mm_own_bounds:
				mm.custom_aabb = bounds
			add_child(mmi)
			cell.puddles.append(mmi)
	for v in cell.puddles.size():
		_fill(cell.puddles[v].multimesh, puddles[v], 16)
	cell.buffers = by_model
	cell.puddle_buffers = puddles
	cell.built = not cell.dirty
	cell.pending.clear()


func _free_cell(cell: CorpseCell) -> void:
	for mmi in cell.layers.values():
		(mmi as Node).queue_free()
	for mmi in cell.puddles:
		mmi.queue_free()
	cell.layers.clear()
	cell.puddles.clear()


## Sets a MultiMesh to the instances in `b` (`stride` floats each), growing it when needed.
static func _fill(mm: MultiMesh, b: PackedFloat32Array, stride: int) -> void:
	var n := b.size() / stride
	if mm.instance_count < n:
		mm.instance_count = maxi(n * 2, 8)
	if n == 0:
		mm.visible_instance_count = 0
		return
	var full := b
	if mm.instance_count > n:
		var nat := MoverRecords.native()
		if nat != null:
			full = nat.pad_mm_buffer(b, mm.instance_count, stride)
		else:
			full = b.duplicate()
			full.resize(mm.instance_count * stride)
	mm.buffer = full
	mm.visible_instance_count = n


## Without the mod's `en`: a GPU creature standing still near the character is posed here, where
## _step counts it as attacking (checked four times a second, by its newest position first).
func _guess_attacks(delta: float, focus: Vector3) -> void:
	_guess_wait -= delta
	if _guess_wait > 0.0 or target == null or not pose_source.is_valid():
		return
	_guess_wait = 0.25
	for c: Creature in _creatures.values():
		if c.walker == null:
			continue
		var family := "spitter" if c.name.contains("spitter") else "biter"
		if Vector2(c.at.x - focus.x, c.at.z - focus.z).length() > float(ATTACK_RANGE[family]) + 1.0:
			continue
		var st: Dictionary = pose_source.call(c.slot)
		if float(st["still"]) > STILL_SECONDS:
			_pose(c)
			c.still = STILL_SECONDS + 0.01


## Poses a creature for this frame; true when a GPU creature has stopped attacking and walks on its
## record again.
func _step(c: Creature, delta: float, focus: Vector3, reported: bool) -> bool:
	var ov: Dictionary = {}
	if _anim_enabled and _overrides.has(c.unit):
		var entry: Dictionary = _overrides[c.unit]
		if _clock <= float(entry["until"]):
			ov = entry
		else:
			_overrides.erase(c.unit)
	var gait_mul := float(ov.get("gait_mul", 1.0))
	var bite_mul := float(ov.get("bite_mul", 1.0))
	var wound := float(_wounds.get(c.unit, 0.0))
	var xf := _pose_now(c)
	var pos := xf.origin
	var moved := Vector2(pos.x - c.last.x, pos.z - c.last.z).length()
	c.last = pos
	var speed := moved / maxf(delta, 0.0001)
	c.speed = lerpf(c.speed, speed, 1.0 - exp(-delta * 10.0))
	var loop: float = _strides.get(c.name, DEFAULT_LOOP)
	c.phase = fposmod(c.phase + (moved / loop * gait_mul + IDLE_LOOPS * delta) * TAU, TAU)
	c.still = c.still + delta if c.speed < STILL_SPEED else 0.0
	var family := "spitter" if c.name.contains("spitter") else "biter"
	var at: Variant = null  # the target's position while attacking
	if reported:
		at = attack_target(c.unit)
	elif c.still > STILL_SECONDS and target != null and target.is_visible_in_tree() \
			and Vector2(pos.x - focus.x, pos.z - focus.z).length() < float(ATTACK_RANGE[family]):
		# A hidden character (in a vehicle, or --clean-shot) isn't being bitten.
		at = focus
	if at == null:
		c.attacking = false
		if c.slot >= 0 and ov.is_empty() and wound == 0.0:
			return true
		var gait := clampf(c.speed / 1.5 * gait_mul, 0.0, 1.0)
		# The body bobs twice a loop, once per step of each tripod.
		xf.origin.y += absf(sin(c.phase)) * 0.025 * gait * _scale_of(c.name)
		if not ov.is_empty():
			xf = _apply_override(xf, ov)
		var model := look_of(c.unit)
		if model == CreatureModels.MECH_MODEL and _mech_paint.has(c.unit):
			# Pose rigs have no gait/wound inputs. Use those channels for paint,
			# keeping B negative so it cannot be mistaken for a GPU mover slot.
			var paint: Color = _mech_paint[c.unit]
			_push(model, xf, paint.r, paint.g, 1.0, -1.0 - paint.b)
		else:
			_push(model, xf, c.phase, maxf(gait, 0.15), 1.0, wound)
		return false
	if not c.attacking:
		c.attacking = true
		c.lunge = 0.0
		c.cycle = _cooldown(c.name, family)
		c.yaw = xf.basis.get_euler().y
	c.lunge += delta
	if c.lunge >= c.cycle:
		c.lunge -= c.cycle
		c.cycle = _cooldown(c.name, family)
	# Face the target, as Factorio's units do while attacking.
	var to: Vector3 = at - pos
	if Vector2(to.x, to.z).length() > 0.05:
		c.yaw = lerp_angle(c.yaw, atan2(-to.x, -to.z), 1.0 - exp(-delta * TURN_RATE))
	xf.basis = Basis(Vector3.UP, c.yaw)
	var size := _scale_of(c.name)
	var forward := -xf.basis.z
	if family == "biter":
		if c.attack_model == "":
			c.attack_model = c.name + "-attack"
		var pose_model := c.attack_model
		# A wriggler's strike runs longer than its cooldown: squeezed into it.
		var wriggler := c.name.contains("wriggler")
		var seconds := minf(WRIGGLER_STRIKE_SECONDS, c.cycle) if wriggler else BITE_SECONDS
		if CreatureModels.pose_slot(pose_model) >= 0:
			# Rears up into the pose and comes down on its target (Factorio's 11 frames: the walk's
			# stance at the first and last, the top at frame 5), quicker down than up; a wriggler
			# rears with its front legs up (frame 3 of 19) and is back on them by frame 12.
			var amount := 0.0
			if c.lunge < seconds:
				amount = _bite_amount(c.lunge / seconds, WRIGGLER_STRIKE_TOP, WRIGGLER_STRIKE_BACK) if wriggler \
					else _bite_amount(c.lunge / seconds)
			var posed_amount := clampf(amount * bite_mul, 0.0, 1.35)
			xf = _posed_body(xf, pose_model, posed_amount, size)
			if not ov.is_empty():
				xf = _apply_override(xf, ov)
			_push(c.name, xf, c.phase, 0.0, _pose_code(pose_model, amount * bite_mul), wound)
			return false
		var bite := (_bite_pulse(c.lunge / seconds) if c.lunge < seconds else 0.0) * bite_mul
		xf.origin += forward * bite * 0.14 * size
		xf.origin.y += maxf(bite, 0.0) * 0.035 * size
		xf.basis = xf.basis * Basis(Vector3.RIGHT, -bite * 0.08)
		if not ov.is_empty():
			xf = _apply_override(xf, ov)
		_push(pose_model if _has_model(pose_model) else c.name, xf, c.phase, 0.0, 1.0, wound)
		return false
	# Spitters brace on their legs, throw the head forward and spit, then settle (Factorio's
	# attack runs forward then backward). The `-attack` model is that stance, legs planted wide
	# (fitted to the sprite's frame 13, where the body barely tilts): it stands in for the walking
	# model over the attack, nodding up a little at the top. Without one the walking model rears.
	var rise := _spit_pulse(c.lunge / SPIT_SECONDS) if c.lunge < SPIT_SECONDS else 0.0
	var spit := maxf(0.0, 1.0 - absf(c.lunge / SPIT_SECONDS - 0.5) * 8.0)
	if c.attack_model == "":
		c.attack_model = c.name + "-attack"
	var stance := c.attack_model
	if CreatureModels.pose_slot(stance) >= 0:
		# Factorio's 14 frames forward, then back: it rises into the stance (frame 13, the pose) and
		# settles, its head thrown forward a little as it spits at the top.
		var up := _rise_amount(c.lunge / SPIT_SECONDS) if c.lunge < SPIT_SECONDS else 0.0
		xf = _posed_body(xf, stance, up, size)
		xf.origin += forward * spit * 0.06 * size
		xf.basis = Basis(xf.basis.x.normalized(), spit * 0.06) * xf.basis
		if not ov.is_empty():
			xf = _apply_override(xf, ov)
		_push(c.name, xf, c.phase, 0.0, _pose_code(stance, up), wound)
		return false
	var pivot := -forward * 0.45 * size  # the back legs
	var reared := rise > SPIT_SWAP and _has_model(c.name + "-attack")
	var tilt := Basis(xf.basis.x.normalized(), rise * (0.08 if reared else 0.32))
	xf.origin += pivot - tilt * pivot + forward * spit * 0.06 * size
	xf.basis = tilt * xf.basis
	if not ov.is_empty():
		xf = _apply_override(xf, ov)
	_push(c.name + "-attack" if reared else c.name, xf, c.phase, 0.0, 1.0, wound)
	return false


static func _apply_override(xf: Transform3D, ov: Dictionary) -> Transform3D:
	var yaw_off := float(ov["yaw_offset"])
	var pitch := float(ov["pitch"])
	var roll := float(ov["roll"])
	var off: Vector3 = ov["offset"]
	var rot := Basis.IDENTITY
	if yaw_off != 0.0:
		rot = rot * Basis(Vector3.UP, yaw_off)
	if pitch != 0.0:
		rot = rot * Basis(Vector3.RIGHT, pitch)
	if roll != 0.0:
		rot = rot * Basis(Vector3.BACK, roll)
	return Transform3D(xf.basis * rot, xf.origin + off)


## The puddles' meshes, made on first use from Factorio's sheet (none without an install). The
## sheet is read and cut on a worker thread (30-49 ms on the main thread at a fight's first corpse).
## True while it is still coming.
func _poll_puddles() -> bool:
	if _puddle_task == -2:
		return false
	if _puddle_task == -1:
		_puddle_task = JobPool.task(_load_puddles.bind(ItemIcons.factorio_data_dir(), _puddle_images), JobPool.FAR, "blood puddles", null, "tex")
		return true
	if not JobPool.task_done(_puddle_task, "tex"):
		return true
	JobPool.task_finish(_puddle_task, "tex")
	_puddle_task = -2
	for image: Image in _puddle_images:
		# The textures themselves are made here: made on the worker, with the renderer on its
		# own thread, the next frame stalled for 600 ms.
		var texture := ImageTexture.create_from_image(image)
		var material := ShaderMaterial.new()
		material.shader = PuddleShader
		material.render_priority = -1  # on the ground, under all smoke, as the scorch marks
		material.set_shader_parameter("sheet", texture)
		material.set_shader_parameter("tint", PUDDLE_TINT)
		material.set_shader_parameter("clock", _clock)
		var plane := PlaneMesh.new()
		plane.size = Vector2(texture.get_width(), texture.get_height()) * PUDDLE_SCALE / 32.0
		plane.material = material
		_puddle_meshes.append(plane)
	return false


static func _load_puddles(data_dir: String, out: Array) -> void:
	var path := data_dir.path_join(PUDDLE_FILE) if data_dir != "" else ""
	if path == "" or not FileAccess.file_exists(path):
		return
	var sheet := Image.load_from_file(path)
	if sheet == null:
		return
	sheet.convert(Image.FORMAT_RGBA8)
	var w := sheet.get_width() / PUDDLE_VARIATIONS
	for v in PUDDLE_VARIATIONS:
		var image := sheet.get_region(Rect2i(v * w, 0, w, sheet.get_height()))
		image.generate_mipmaps()
		out.append(image)


func _exit_tree() -> void:
	_told.clear()
	CorpsePictures.finish()
	if _puddle_task >= 0:
		JobPool.task_finish(_puddle_task, "tex")
		_puddle_task = -2


func _cooldown(name: String, family: String) -> float:
	var base: float = SPITTER_ATTACK_SECONDS if family == "spitter" else float(BITER_ATTACK_SECONDS.get(name, 35.0 / 60.0))
	return base * (1.0 + randf_range(-COOLDOWN_DEVIATION, COOLDOWN_DEVIATION))


## The live model in its dying animation: legs still, it falls the way its corpse lies (or, with
## no pose for it, rolls onto its side and sinks).
func _collapse(d: Dying) -> Transform3D:
	var t := _smooth01(d.age / d.seconds)
	var xf := d.xform
	if d.heap:
		# Slumps flat and spreads a little, as the spawner's corpse picture lies.
		xf.basis = xf.basis * Basis.from_scale(Vector3(1.0 + 0.15 * t, 1.0 - 0.85 * t, 1.0 + 0.15 * t))
		return xf
	var corpse := d.corpse if d.corpse != "" else d.name + "-corpse"
	if not _fall(corpse).is_empty():
		return _posed_body(xf, corpse, _fall_amount(d), _scale_of(d.name))
	var side := 1.0 if int(d.phase * 7.0) % 2 == 0 else -1.0
	xf.basis = Basis(-xf.basis.z.normalized(), t * 0.6 * side) * xf.basis
	xf.origin.y -= t * 0.12 * _scale_of(d.name)
	return xf


## How far into its fall a dying creature is: slow to start, quick at the end (Factorio's dying
## frames are much the same).
func _fall_amount(d: Dying) -> float:
	return _smooth01(d.age / d.seconds) * clampf(d.age / d.seconds, 0.0, 1.0)


## A creature's transform turned `amount` of the way its pose model's body lies (creature_poses.json:
## the body's middle at rest and posed, its turn and scale), at a tier's size `k`.
func _posed_body(xf: Transform3D, pose_model: String, amount: float, k: float) -> Transform3D:
	var fall := _fall(pose_model)
	if fall.is_empty() or amount <= 0.0:
		return xf
	var nat := MoverRecords.native()
	if nat != null:
		var pose_key := str(fall.get("_key", ""))
		if pose_key != "":
			return nat.creature_posed_body(xf, pose_key, amount, k)
	var at: Vector3 = fall["at"] * k
	var to: Vector3 = fall["to"] * k
	var turn := Basis(Quaternion.IDENTITY.slerp(fall["turn"], amount)).scaled(Vector3.ONE * lerpf(1.0, fall["scale"], amount))
	return xf * Transform3D(turn, at.lerp(to, amount) - turn * at)


## INSTANCE_CUSTOM.a for the walking model with its legs `amount` of the way into a pose model's
## (creature_models.gd), or 1 (none) where the family has no legs for it.
static func _pose_code(pose_model: String, amount: float) -> float:
	var slot := CreatureModels.pose_slot(pose_model)
	if slot < 0:
		return 1.0
	return 2.0 + float(slot) + clampf(amount, 0.0, 1.0) * CreatureModels.POSE_SCALE


## Factorio's dying sheets take turns with four falls round the 16 directions (direction d falls the
## (d mod 4)th way), each with its corpse model ("-corpse", "-corpse-1" to "-corpse-3",
## tools/models/creature_pose.py): the corpse goes by the direction it died facing, turned to it.
func _pick_corpse(d: Dying) -> void:
	var yaw := d.xform.basis.get_euler().y
	var dir := posmod(roundi(-yaw / TAU * 16.0), 16)
	var variant := dir % 4
	var model := _corpse_variant(d.name, variant)
	if not _has_or_comes(model):
		model = d.name + "-corpse"
	d.corpse = model
	var origin := d.xform.origin
	d.xform = Transform3D(Basis(Vector3.UP, Wire.direction_yaw(dir)), origin)


## How a creature (any tier) falls into its corpse: {at, to: Vector3, turn: Quaternion, scale}
## at the family's size, or {} without a fitted pose.
func fall_of(name: String) -> Dictionary:
	return _fall(name + "-corpse")


## The same for a corpse model (a tier's, or a variant: "small-biter-corpse-2").
func _fall(corpse: String) -> Dictionary:
	if not _falls_loaded:
		_falls_loaded = true
		var text := FileAccess.get_file_as_string(POSES_PATH)
		var parsed = JSON.parse_string(text) if text != "" else null
		if parsed is Dictionary:
			var nat := MoverRecords.native()
			for key in parsed:
				var e: Dictionary = parsed[key]
				var a: Array = e.get("at", [0, 0, 0])
				var b: Array = e.get("to", [0, 0, 0])
				var q: Array = e.get("turn", [0, 0, 0, 1])
				var at_v := Vector3(float(a[0]), float(a[1]), float(a[2]))
				var to_v := Vector3(float(b[0]), float(b[1]), float(b[2]))
				var turn_q := Quaternion(float(q[0]), float(q[1]), float(q[2]), float(q[3])).normalized()
				var sc_f := float(e.get("scale", 1.0))
				var key_s := str(key)
				_falls[key] = {"at": at_v, "to": to_v, "turn": turn_q, "scale": sc_f, "_key": key_s}
				if nat != null:
					nat.register_creature_pose(key_s, at_v, to_v, turn_q, sc_f)
	# Asked every frame for every biting, spitting or dying creature: each name looked up once.
	var known: Variant = _fall_names.get(corpse)
	if known != null:
		return known
	var model := CreatureModels.base_model(corpse)
	var found = _falls.get(model if model != "" else corpse)
	var out: Dictionary = found if found is Dictionary else {}
	_fall_names[corpse] = out
	return out


## A quick jaw/body strike over the bite animation: ease back, snap forward, recoil and rest.
func _bite_pulse(phase: float) -> float:
	if phase < 0.2:
		return -0.25 * _smooth01(phase / 0.2)
	if phase < 0.35:
		return lerpf(-0.25, 1.0, _smooth01((phase - 0.2) / 0.15))
	if phase < 0.45:
		return 1.0
	if phase < 0.75:
		return 1.0 - _smooth01((phase - 0.45) / 0.3)
	return 0.0


## The biter's bite as a share of its pose: up to the top at frame 5 of 11, down to the walk's
## stance by frame 9 (a wriggler's strike: `top` and `back` its own).
static func _bite_amount(phase: float, top := BITE_TOP, back := BITE_BACK) -> float:
	if phase < top:
		return _smoothstep01(phase / top)
	return 1.0 - _smoothstep01((phase - top) / (back - top))


## The spitter's rise as a share of its stance: Factorio's 14 frames forward to it, then back.
static func _rise_amount(phase: float) -> float:
	return _smoothstep01(phase * 2.0) if phase < 0.5 else _smoothstep01((1.0 - phase) * 2.0)


static func _smoothstep01(value: float) -> float:
	var t := clampf(value, 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


## Rearing to spit: up over the first part, held at the top, down at the end.
func _spit_pulse(phase: float) -> float:
	return _smooth01(phase / 0.4) if phase < 0.5 else _smooth01((1.0 - phase) / 0.4)


func _smooth01(value: float) -> float:
	var t := clampf(value, 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


func _scale_of(name: String) -> float:
	var alias = CreatureModels.ALIASES.get(name)
	if alias != null:
		return float(alias[1])
	if name.ends_with("-strafer-pentapod") or name.ends_with("-stomper-pentapod"):
		if name.begins_with("small-"):
			return 0.5625
		if name.begins_with("medium-"):
			return 0.75
	return 1.0


## Whether a model is there or still being loaded: only one that doesn't exist is given up (a kind's first dead was).
func _has_or_comes(model: String) -> bool:
	return _has_model(model) or not _missing.has(model)


func _has_model(model: String) -> bool:
	if _missing.has(model):
		return false
	if _layers.has(model) or CorpseStumps.is_stump(model):
		return true
	if not ModelLibrary.ready(model):
		return false  # being made on a worker thread: drawn once it is
	if ModelLibrary.mesh_for(model) == null:
		_missing[model] = true
		return false
	return not (CorpsePictures.wanted(model) and CorpsePictures.coming())


## The layer of a model's live creatures in one LIVE_CELL square, made when first asked; null while
## the model is still being made.
func _layer(model: String, cell: Vector2i) -> Layer:
	if not _has_model(model):
		return null
	var cells: Dictionary = _layers.get(model, {})
	if cells.is_empty():
		_layers[model] = cells
	var layer: Layer = cells.get(cell)
	if layer == null:
		layer = Layer.new()
		layer.model = model
		layer.cell = cell
		layer.mmi = _new_layer(model)
		layer.mover = _mover_meshes.get(model) != null
		cells[cell] = layer
	return layer


## Room for `n` instances in a layer's MultiMesh and buffer (grown to twice that: it is written whole).
static func _ensure(layer: Layer, n: int) -> void:
	var mm := layer.mmi.multimesh
	if mm.instance_count >= n and layer.buffer.size() == mm.instance_count * 16:
		return
	var count := maxi(mm.instance_count, 8)
	while count < n:
		count *= 2
	if count != mm.instance_count:
		mm.instance_count = count  # empties the MultiMesh: written again whole (_flush)
		layer.shown = -1
	layer.buffer.resize(count * 16)
	layer.dirty = true


func _push(model: String, xf: Transform3D, phase: float, gait: float, pose := 1.0, wound := 0.0) -> void:
	var layer := _layer(model, _cell_of(xf.origin))
	if layer == null:
		return
	# Appended in place: taking the packed array out into a variable and putting it back copied the
	# whole buffer for every creature.
	_append_instance(layer.posed, xf, phase, gait, pose, wound)
	layer.low = layer.low.min(xf.origin)
	layer.high = layer.high.max(xf.origin)
	if _stepping != null:
		_stepping.drawn = layer.posed.slice(layer.posed.size() - 16)
		_stepping.drawn_model = model
		_stepping.drawn_at = xf.origin


## A skipped creature, drawn as it was last.
func _push_drawn(c: Creature) -> void:
	var layer := _layer(c.drawn_model, _cell_of(c.drawn_at))
	if layer == null:
		return
	_append_drawn(layer.posed, c.drawn)
	layer.low = layer.low.min(c.drawn_at)
	layer.high = layer.high.max(c.drawn_at)


## Appends `drawn` to the bucket's buffer in place (as _append_instance does).
static func _append_drawn(b: PackedFloat32Array, drawn: PackedFloat32Array) -> void:
	b.append_array(drawn)


## MultiMesh buffer: a 3x4 transform (rows) then the custom data (phase, gait, wound or 0, the pose:
## 1 none, else _pose_code's).
static func _append_instance(b: PackedFloat32Array, xf: Transform3D, phase: float, gait: float, pose := 1.0, wound := 0.0) -> void:
	var x := xf.basis.x
	var y := xf.basis.y
	var z := xf.basis.z
	var o := xf.origin
	b.append_array([x.x, y.x, z.x, o.x, x.y, y.y, z.y, o.y, x.z, y.z, z.z, o.z, phase, gait, wound, pose])


func _new_layer(model: String) -> MultiMeshInstance3D:
	var mmi := MultiMeshInstance3D.new()
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	if CorpseStumps.is_stump(model):
		mm.mesh = CorpseStumps.mesh(model)
		mmi.multimesh = mm
		add_child(mmi)
		return mmi
	var picture := CorpsePictures.mesh(model) if CorpsePictures.wanted(model) else null
	if picture != null:
		mm.mesh = picture
		mmi.multimesh = mm
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mmi)
		return mmi
	var mesh: Mesh = _mover_meshes.get(model)
	if mesh == null:
		mesh = ModelLibrary.mesh_for(model)
		mark_rigid(mesh)  # drawn by its instance transform: lifted whole by its origin
	if not _source_meshes.has(model):
		_bind_source(model, ModelLibrary.mesh_for(model))
	ModelLods.request_view_lods(mesh as ArrayMesh)
	mm.mesh = ModelLods.lod_copy(mesh) if ModelLods.lod_copy(mesh) != null else mesh
	mmi.multimesh = mm
	add_child(mmi)
	return mmi


func _bind_source(model: String, mesh: Mesh) -> void:
	_source_meshes[model] = mesh
	var stride := float(LOOP_DISTANCE.get(model, DEFAULT_LOOP))
	if mesh != null and mesh.has_meta(CreatureModels.STRIDE_META):
		stride = float(mesh.get_meta(CreatureModels.STRIDE_META))
	_strides[model] = stride


## Reloads any creature or corpse layer whose underlying ModelLibrary mesh changed (e.g. a model
## pack switch or add-on transient pack override).
func _refresh_models() -> void:
	_model_gen = ModelLibrary.generation
	_missing.clear()
	var changed_strides := {}
	for model: String in _source_meshes.keys():
		if not ModelLibrary.ready(model):
			continue
		var fresh := ModelLibrary.mesh_for(model)
		if fresh == _source_meshes[model]:
			continue
		var before := float(_strides.get(model, DEFAULT_LOOP))
		_bind_source(model, fresh)
		if before != float(_strides[model]):
			changed_strides[model] = TAU / float(_strides[model])
		_mover_meshes.erase(model)
		var mover_mesh := _mover_mesh(model)
		var active_mesh: Mesh = mover_mesh if mover_mesh != null else fresh
		if active_mesh != null:
			ModelLods.request_view_lods(active_mesh as ArrayMesh)
			var lods := ModelLods.lod_copy(active_mesh)
			var use_mesh: Mesh = lods if lods != null else active_mesh
			if _layers.has(model):
				var cells: Dictionary = _layers[model]
				for layer: Layer in cells.values():
					layer.mover = mover_mesh != null
					layer.mmi.multimesh.mesh = use_mesh
					layer.lods = lods != null
					layer.still = false
		if fresh != null:
			ModelLods.request_view_lods(fresh as ArrayMesh)
			var clods := ModelLods.lod_copy(fresh)
			var cmesh: Mesh = clods if clods != null else fresh
			for cell: CorpseCell in _cells.values():
				if cell.layers.has(model):
					(cell.layers[model] as MultiMeshInstance3D).multimesh.mesh = cmesh
	# A corpse that is a picture with one pack and a model with another: its squares are laid again.
	for cell: CorpseCell in _cells.values():
		for model: String in CorpsePictures.SCALES:
			var mmi: MultiMeshInstance3D = cell.layers.get(model)
			var picture := CorpsePictures.mesh(model)
			if mmi != null and picture != null and (mmi.multimesh.mesh == picture) != CorpsePictures.wanted(model):
				mmi.queue_free()
				cell.layers.erase(model)
				cell.dirty = true
	# Update stored GPU coefficients once on a pack change, including walkers
	# temporarily posed here. No actor scan on ordinary model loads.
	if not changed_strides.is_empty():
		for c: Creature in _creatures.values():
			if c.slot >= 0 and changed_strides.has(c.name):
				stride_changed.emit(c.unit, float(changed_strides[c.name]))


## Swaps a layer to its mesh's copy with view LODs once that is made (ModelLods.request_view_lods);
## true once it has it.
static func _use_lods(mmi: MultiMeshInstance3D) -> bool:
	var copy := ModelLods.lod_copy(mmi.multimesh.mesh)
	if copy != null:
		mmi.multimesh.mesh = copy
		return true
	return false


## Each layer's walkers (when they changed) and this frame's posed creatures to its MultiMesh, its
## bounds, level of detail and shadows; layers left empty LIVE_IDLE seconds are freed.
func _flush(focus: Vector3, delta := 0.0) -> void:
	# A layer of walkers only that nothing changed in is left alone until the focus moves LIVE_MOVED
	# tiles (its shadows go by the distance from the focus), a layer still waiting for its view LODs
	# looked at again twice a second: a wave spread over the map keeps a hundred layers, and running
	# with exoskeletons the focus moves a tile every couple of frames.
	var moved := focus.distance_squared_to(_flushed_at) > LIVE_MOVED * LIVE_MOVED
	if moved:
		_flushed_at = focus
	var lod_beat := Engine.get_process_frames() % 30 == 0
	# Layers left empty (a wave walking on leaves dozens behind) are freed after LIVE_IDLE, looked
	# for once a second.
	var sweep := _clock >= _idle_sweep_at
	if sweep:
		_idle_sweep_at = _clock + 1.0
	var gone: Array = []
	layers_seen = 0
	var vp: Viewport = get_viewport() if is_inside_tree() else null
	var want_mv := records != null and Settings.temporal_aa_active(vp)
	var c_even := 0.0
	var c_odd := 0.0
	var inv_rate := 1.0 / 60.0
	if want_mv:
		var cl := records.clocks()
		c_even = MoverRecords._f32(cl.x)
		c_odd = MoverRecords._f32(cl.y)
		inv_rate = 1.0 / maxf(records.rate, 1.0)
	for model in _layers:
		var layers: Dictionary = _layers[model]
		for cell in layers:
			var layer: Layer = layers[cell]
			var posed := layer.posed.size() / 16
			var walkers := layer.walkers.size()
			var mv_wake := (not mv_skip_idle and want_mv and walkers > 0) or (_mv_active and not want_mv and walkers > 0) or (want_mv and not _mv_active and walkers > 0)
			if layer.still and posed == 0 and not layer.dirty and not moved and not sweep and (layer.lods or not lod_beat) and not mv_wake:
				continue
			layers_seen += 1
			var mm := layer.mmi.multimesh
			var total := walkers + posed
			if total == 0:
				layer.dirty = false
				layer.mv_settle = 0
				if layer.shown != 0:
					mm.visible_instance_count = 0
					layer.shown = 0
					layer.idle_since = _clock
				layer.still = true
				if _clock - layer.idle_since > LIVE_IDLE:
					gone.append([layers, cell])
				continue
			_ensure(layer, total)
			var mv_busy := false
			if want_mv and walkers > 0:
				var active_now: bool = records.batch_any_active(layer.slots, walkers, c_even, c_odd, inv_rate) if mv_skip_idle else true
				var need_mv: bool = not mv_skip_idle or not _mv_active or layer.dirty or layer.mv_settle > 0 or active_now
				if need_mv:
					if active_now:
						layer.mv_settle = 2
					elif layer.dirty or not _mv_active:
						layer.mv_settle = maxi(layer.mv_settle, 1)
					else:
						layer.mv_settle -= 1
					layer.buffer = records.batch_write_xforms(layer.slots, walkers, layer.buffer, c_even, c_odd, inv_rate, 1)
					layer.dirty = true
				mv_busy = not mv_skip_idle or layer.mv_settle > 0 or active_now
			elif _mv_active and not want_mv and walkers > 0:
				layer.mv_settle = 0
				var nat := MoverRecords.native()
				if nat != null:
					layer.buffer = nat.pack_creature_walkers_identity(layer.slots, walkers, cell.x, cell.y, LIVE_CELL, layer.buffer)
				else:
					var wb := layer.buffer
					var centre := (Vector2(layer.cell) + Vector2(0.5, 0.5)) * LIVE_CELL
					for i in walkers:
						var w: Creature = layer.walkers[i]
						var wo := i * 16
						wb[wo] = 1.0
						wb[wo + 1] = 0.0
						wb[wo + 2] = 0.0
						wb[wo + 3] = centre.x
						wb[wo + 4] = 0.0
						wb[wo + 5] = 1.0
						wb[wo + 6] = 0.0
						wb[wo + 7] = 0.0
						wb[wo + 8] = 0.0
						wb[wo + 9] = 0.0
						wb[wo + 10] = 1.0
						wb[wo + 11] = centre.y
						wb[wo + 12] = 0.0
						wb[wo + 13] = 0.0
						wb[wo + 14] = float(w.slot + 1)
						wb[wo + 15] = 1.0
				layer.dirty = true
			if posed > 0:
				var nat := MoverRecords.native()
				var b: PackedFloat32Array
				if nat != null:
					b = nat.combine_creature_layer_buf(layer.buffer, walkers, layer.posed, mm.instance_count)
				else:
					b = layer.buffer.slice(0, walkers * 16)
					b.append_array(layer.posed)
					b.resize(mm.instance_count * 16)
				RenderingServer.multimesh_set_buffer(mm.get_rid(), b)
				mv_uploads += 1
				layer.dirty = false
			elif layer.dirty:
				RenderingServer.multimesh_set_buffer(mm.get_rid(), layer.buffer)
				mv_uploads += 1
				layer.dirty = false
			if layer.shown != total:
				mm.visible_instance_count = total
				layer.shown = total
			# Walkers are drawn within a few tiles of their square (a step behind their newest
			# position, which put them in it); posed ones are bounded by where they are this frame (a
			# behemoth reaches a few tiles from its origin). Out of view or out of a shadow split, a
			# layer isn't drawn there.
			var box := AABB()
			if walkers > 0:
				box = AABB(Vector3(cell.x * LIVE_CELL - 6.0, -2.0, cell.y * LIVE_CELL - 6.0), Vector3(LIVE_CELL + 12.0, 12.0, LIVE_CELL + 12.0))
			if posed > 0:
				var low: Vector3 = layer.low - Vector3(5.0, 2.0, 5.0)
				var high: Vector3 = layer.high + Vector3(5.0, 8.0, 5.0)
				var pb := AABB(low, high - low)
				box = box.merge(pb) if walkers > 0 else pb
				layer.posed.clear()
				layer.low = Vector3.INF
				layer.high = -Vector3.INF
			if box != layer.box:
				layer.box = box
				layer.mmi.custom_aabb = box
				if mm_own_bounds:
					layer.mmi.multimesh.custom_aabb = box
			if not layer.lods:
				layer.lods = _use_lods(layer.mmi)
			layer.still = posed == 0 and not mv_busy
			var centre := (Vector2(cell) + Vector2(0.5, 0.5)) * LIVE_CELL
			var near := centre.distance_to(Vector2(focus.x, focus.z)) <= LIVE_SHADOW_RANGE + LIVE_CELL * 0.71
			var cast := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if near else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if layer.cast != cast:
				layer.cast = cast
				layer.mmi.cast_shadow = cast
	_mv_active = want_mv
	for g in gone:
		var layers: Dictionary = g[0]
		(layers[g[1]] as Layer).mmi.queue_free()
		layers.erase(g[1])
