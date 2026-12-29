extends Node3D
## Items on belts far away (#2, B2): past the area where belt_items.gd draws every item, each lane
## of each belt is drawn as flat icons of what it carries, the way Factorio's zoomed-out view
## reads. The mod sends what each lane carries per chunk when it changes (`bfar`), out to the
## "Belt items far away" distance, which this asks for (`bfar` command). One MultiMesh per chunk per
## item; the shader leaves out the belts belt_items.gd draws the real items of: each icon carries its
## belt's centre, and a belt whose centre lies in the square the items were read round has no
## icons, so the two hand over belt by belt with nothing drawn twice (a 2-tile overlap drew items
## twice there).
##
## A lane is drawn with as many icons as it holds items (`bfar` c, up to 4 a belt), so a full belt
## reads full (G17), piled when stack inserters put more items on it than that (`bfar` h). A chunk full of belts is thousands of icons: their buffers are worked out on a
## worker thread (Job), and the MultiMeshes made from them within a few milliseconds a frame. An
## item's icon not loaded yet is loaded on a worker too (IconJob), and its chunks wait for it: a
## tinted icon is composed pixel by pixel, which is what made one message take 30 ms (D6's probe).

const RtMarks := preload("res://scripts/debug/rt_marks.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ItemIcons := preload("res://scripts/world/item_icons.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const LaneInset := preload("res://scripts/world/belt_lane_inset.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const LaneShader := preload("res://shaders/belt_lane_icon.gdshader")
const LaneModelShader := preload("res://shaders/belt_lane_model.gdshader")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const Looks := preload("res://scripts/world/looks.gd")
const PerfLog := preload("res://scripts/world/perf_log.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Switches := preload("res://scripts/switches.gd")
const Wire := preload("res://scripts/util/wire.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

static var _nat: Object = _init_nat()


static func _init_nat() -> Object:
	if not ClassDB.class_exists(&"WiresNative"):
		NativeLibrary.ensure()
	return ClassDB.instantiate(&"WiresNative") if ClassDB.class_exists(&"WiresNative") else null


static func _native() -> Object:
	if _nat == null and ClassDB.class_exists(&"WiresNative"):
		_nat = ClassDB.instantiate(&"WiresNative")
	return _nat

## Before the mod says which square it read (an older mod), lane icons start this far inside the
## distance round the focus, so there is no gap.
const NEAR_OVERLAP := 2.0
## Floats per icon in a MultiMesh buffer: its transform (12) and custom data (its belt's centre).
const STRIDE := 16
## As big as the items' cards near the focus (item_cards.gd), so the hand-over doesn't show.
const ICON := 0.32
## A lane's centre is this far either side of the belt's (measured in 2.1.23).
const LANE := 0.234
## A pile's copies: as belt_items.gd piles an icon card's (ItemCards.CARD_PILE).
const PILE := 0.07
const AHEADS := [Vector2(0, -1), Vector2(1, 0), Vector2(0, 1), Vector2(-1, 0)]
const RIGHTS := [Vector2(1, 0), Vector2(0, 1), Vector2(-1, 0), Vector2(0, -1)]
## A far pile's copies turn this much more each, as near ones (ItemCards.turn_for).
const PILE_TURN := ItemCards.PILE_TURN
## Neighbouring icons on a full lane overlap: every other one sits this much higher, so they don't
## fight over the pixels they share (as belt_items.gd's LAYER_STEP).
const LAYER_STEP := 0.006
## Main-thread time a frame may spend making chunks' MultiMeshes: its slice in frame_budget.gd
## (`lanes`).
## --belt-lane-vcull=off: keep near/far lane culling in the fragment shader only instead of discarding in vertex().
static var belt_lane_vcull := Switches.on("--belt-lane-vcull")
## (--belt-v2-far-yield=on|off, default on): near V2 shaders yield tiles owned by live far belt icons.
static var v2_far_yield := Switches.on("--belt-v2-far-yield", true)
## --far-belt-3d-dist=<tiles|all>: distance from hand_over_centre() within which far belt chunks draw
## 3D item models instead of flat icons ("all" keeps 3D models at every distance).
static var _far_3d_cli := false
static var _far_3d_debug := false
static var far_3d_dist := _far_3d_dist_arg()
const FAR_3D_BY_QUALITY := {"low": 18.0, "medium": 48.0, "high": 64.0, "ultra": 80.0}
## --far-belt-variants=on: draw model variants on far belts (default off: one mesh kind per item far away).
static var far_belt_variants: bool:
	get:
		return Job.far_variants
	set(v):
		Job.far_variants = v
## --far-item-pbr=full: bind ORM and normal textures on far belt items instead of scalar roughness/metallic.
static var far_item_pbr_full := Switches.has("--far-item-pbr=full")
const FAR_3D_HYSTERESIS := 8.0


static func _far_3d_dist_arg() -> float:
	for a in Switches.args():
		if a.begins_with("--far-belt-3d-dist="):
			_far_3d_cli = true
			var v := a.get_slice("=", 1)
			if v == "all":
				return -1.0
			if v.is_valid_float():
				return maxf(0.0, v.to_float())
	return 48.0

var protos: ProtoDB
var world: WorldMirror
## --belt-radius=view (default) drives the belt radius from the camera's ground view; =manual uses the
## Settings -> Graphics -> Belt item distance slider as before.
static var belt_radius_mode := Switches.value("--belt-radius", "view")


static func is_view_radius() -> bool:
	return belt_radius_mode != "manual"


const VIEW_INTERVAL := 0.25
# Session override from the Belt V2 debug page. -1 follows launch settings, 0 follows camera.
var debug_radius := -1
var camera_enabled := true
var view_target := -1
var _view_timer := 0.0
var _view_low_for := 0.0
var _view_init := 48
## Tiles from the focus; 0 draws nothing. Sent to the mod when it changes or after a (re)connect.
var distance := 160
## --far-belt-items=view (default): belts past the Belt item distance, out to the farthest real chunk the
## view can subscribe (its square's corners and the camera's look-ahead cone, world.gd), show icons of what each lane last carried (`bfar` r = far_distance()), as before the near and far
## distances became one; the simulated square (`bfar` n, `near`) stays the Belt item distance, so the
## near simulation costs nothing more (the bridge reads far lanes on its own budget, belts_last).
## =<tiles>: that far instead. =off: `distance` is the Belt item distance, no icons past it (as before).
static var far_items_mode := Switches.value("--far-belt-items", "view")
## The bridge's cap on `bfar` r (belt_items.lua set_far).
const FAR_ITEMS_MAX := 1024


## How far far lane icons go (`distance`) for the Belt item distance `belt_d` (tiles) and the real
## chunks drawn round the focus (`view_chunks`, world.view_radius), by --far-belt-items `mode`. The
## chunks drawn are a square (corners sqrt 2 out) or the camera's cone (ViewPriority.cone_radius, up to
## 1.6 times out, round the camera's chunk, not the character): a circle of view_chunks * 32 ended the
## icons well inside the belts drawn. The bridge reads only subscribed chunks, so a reach past them costs nothing.
static func far_distance(belt_d: int, view_chunks: int, mode: String = far_items_mode) -> int:
	if belt_d <= 0 or mode == "off":
		return belt_d
	var want := ceili(float(ViewPriority.cone_radius(view_chunks, 0) + 1) * 32.0 * sqrt(2.0)) + 32
	if mode.is_valid_int():
		want = int(mode)
	return maxi(belt_d, mini(want, FAR_ITEMS_MAX))
## Tiles from the focus within which the mod may send items on belts moving (belt_items.gd draws
## them), sent with the `bfar` command (n): the Belt item distance, up to MOVING_MAX. How far they
## really move is as far as `cap` allows: the most items and lanes an update reads (Moving belt items,
## `bfar` m), ring by ring from the focus; the mod says where it stopped (bi fr) and the icons
## start there.
var near := 24
const MOVING_MAX := 640

## --belt-fullsim (off by default; art-src plan belt-fullsim W1/W4): the bridge simulates every lane out to
## the far icon distance (`bfar` fs, the simulated radius, clamped to MOVING_MAX), while moving items are
## drawn only within the draw window (`bfar` n): the Belt item distance, or --belt-fullsim-draw=<tiles>, at
## most FULLSIM_DRAW_MAX (the lattice's mask covers 512 tiles and wraps). Past the window lanes are
## simulated but drawn as far icons, so the frame costs what it did. Off: `bfar` has no `fs` and `n` is
## `near`, byte for byte as before. Set live by the debug menu's Simulation tab (taken at the next send).
static var fullsim := Switches.on("--belt-fullsim", false)
static var fullsim_draw := _int_arg("--belt-fullsim-draw", 0)
const FULLSIM_DRAW_MAX := 256
## (W4) The client's cap governor: the simulation's ms a tick over fullsim_ms, or its lanes + items over
## fullsim_cap (0: no count cap), for FS_GOV_JOBS jobs running shrinks the simulated radius FS_GOV_STEP of
## the way toward the draw window (never below it); under FS_GOV_LOW of the target (and the count under
## FS_GOV_LOW of the cap) for FS_GOV_GROW_JOBS jobs grows it back a step, at most every FS_GOV_MSEC.
## --belt-fullsim-cap=<n> (lanes + items, default FULLSIM_CAP), --belt-fullsim-ms=<ms> (default 1.5).
static var fullsim_cap := _int_arg("--belt-fullsim-cap", FULLSIM_CAP)
## (W0 measured; the bridge's fs_cap is the same.)
const FULLSIM_CAP := 200000
static var fullsim_ms := _float_arg("--belt-fullsim-ms", 1.5)
const FS_GOV_JOBS := 3
const FS_GOV_GROW_JOBS := 10
const FS_GOV_STEP := 0.15
const FS_GOV_LOW := 0.6
const FS_GOV_MSEC := 2000
const FS_GOV_QUANTUM := 8
## The governor's radius now (tiles), -1: the target (fullsim_target()).
var fs_gov := -1
## (ups_governor.gd FULLSIM_STEPS, set by main.gd) The share of the way from the draw window out to the
## target the UPS governor leaves the simulated radius (1: all of it).
var fs_ups_hold := 1.0
var _fs_over := 0
var _fs_under := 0
var _fs_changed_msec := -1000000
var _sent_fs := -1
## (telemetry) The last job's figures (belt_items.gd fullsim_heard) and when the line was printed.
var fs_last := {}
var _fs_line_msec := 0
var fs_line := ""


static func _int_arg(flag: String, default_val: int) -> int:
	var v := Switches.value(flag, "")
	return maxi(0, int(v)) if v.is_valid_int() else default_val


static func _float_arg(flag: String, default_val: float) -> float:
	var v := Switches.value(flag, "")
	return maxf(0.01, v.to_float()) if v.is_valid_float() else default_val


## The square (half side, tiles) moving items are drawn in: `near` while full-view is off, else the
## Belt item distance or --belt-fullsim-draw, at most FULLSIM_DRAW_MAX.
func draw_window() -> int:
	if not fullsim:
		return near
	return clampi(fullsim_draw if fullsim_draw > 0 else near, 0, FULLSIM_DRAW_MAX)


## The simulated radius full-view asks for before the governor: the far icon distance, at least the draw
## window, at most MOVING_MAX; 0 while off (or nothing drawn).
func fullsim_target() -> int:
	var w := draw_window()
	if not fullsim or w <= 0:
		return 0
	return clampi(maxi(distance, w), w, MOVING_MAX)


## The simulated radius sent (`bfar` fs): the target as the governor has it, never below the draw window.
func sim_radius() -> int:
	var t := fullsim_target()
	if t <= 0:
		return 0
	var w := draw_window()
	var held := w + floori(float(t - w) * clampf(fs_ups_hold, 0.0, 1.0))
	return clampi(mini(fs_gov if fs_gov >= 0 else t, held), w, t)


## (W4) A belt job's figures (belt_items.gd): `sim_ms` the simulation's ms a tick (<0: no ticks stepped),
## `count` its lanes + items. Moves the governor's radius (sent by _process). Returns whether it moved.
func fullsim_heard(sim_ms: float, count: int, now_msec: int = -1, figures: Dictionary = {}) -> bool:
	if not figures.is_empty():
		fs_last = figures
	var t := fullsim_target()
	if t <= 0:
		fs_gov = -1
		_fs_over = 0
		_fs_under = 0
		return false
	if now_msec < 0:
		now_msec = Time.get_ticks_msec()
	var w := draw_window()
	var r := sim_radius()
	var over := sim_ms > fullsim_ms or (fullsim_cap > 0 and count > fullsim_cap)
	var under := sim_ms >= 0.0 and sim_ms < fullsim_ms * FS_GOV_LOW \
		and (fullsim_cap <= 0 or float(count) < float(fullsim_cap) * FS_GOV_LOW)
	if sim_ms < 0.0 and not over:
		return false
	_fs_over = _fs_over + 1 if over else 0
	_fs_under = _fs_under + 1 if under else 0
	if now_msec - _fs_changed_msec < FS_GOV_MSEC:
		return false
	var to := r
	if _fs_over >= FS_GOV_JOBS and r > w:
		to = w + floori(float(r - w) * (1.0 - FS_GOV_STEP) / FS_GOV_QUANTUM) * FS_GOV_QUANTUM
	elif _fs_under >= FS_GOV_GROW_JOBS and r < t and not bridge_loading:
		to = mini(t, w + ceili(float(r - w) / (1.0 - FS_GOV_STEP) / FS_GOV_QUANTUM) * FS_GOV_QUANTUM + FS_GOV_QUANTUM)
	to = clampi(to, w, t)
	if to == r:
		return false
	fs_gov = -1 if to >= t else to
	_fs_over = 0
	_fs_under = 0
	_fs_changed_msec = now_msec
	return true


## (W4) The once-a-second `belt-fullsim:` line from the last job's figures (empty with none).
func fullsim_line() -> String:
	var f := fs_last
	if f.is_empty():
		return ""
	var corr := ""
	if f.has("corr"):
		# (W5a, the simulation's correction_stats this second) corrections inside / outside the draw window:
		# items moved, mean and most tiles; changes gated and lines re-emitted; lines and items outside it.
		var c: Dictionary = f["corr"]
		corr = " corr in %d %.2f/%.2f out %d %.2f/%.2f gated %d reemit %d outside %d lines %d items" % [
			int(c.get("in_moved", 0)), float(c.get("in_mean", 0.0)), float(c.get("in_most", 0.0)),
			int(c.get("out_moved", 0)), float(c.get("out_mean", 0.0)), float(c.get("out_most", 0.0)),
			int(c.get("gated", 0)), int(c.get("reemitted", 0)), int(c.get("lines_out", 0)), int(c.get("items_out", 0))]
	return "belt-fullsim: radius %d (target %d, gov %s) loaded %.0f draw %d lanes %d items %d lines %d asleep %.0f%% sim %.3f ms/t relink %.2f ms/s job %.1f ms asks %d (view %d, lat %d, out %d, unknown %d) held %d" % [
		sim_radius(), fullsim_target(), "free" if fs_gov < 0 else str(fs_gov), float(f.get("loaded", -1.0)), draw_window(),
		int(f.get("lanes", 0)), int(f.get("items", 0)), int(f.get("lines", 0)), 100.0 * float(f.get("asleep", 0.0)),
		float(f.get("sim_ms", 0.0)), float(f.get("relink_ms", 0.0)), float(f.get("job_ms", 0.0)), int(f.get("asks", 0)),
		int(f.get("ask_view", 0)), int(f.get("ask_lat", 0)), int(f.get("ask_out", 0)), int(f.get("ask_unknown", 0)), int(f.get("ask_held", 0))] + corr


## The `bfar` command as sent now: full-view adds `fs` (0 once it was on and is off again) and sends the
## draw window as `n`; off, the same fields as before.
func bfar_command() -> Dictionary:
	var msg := {"t": "bfar", "r": distance, "n": draw_window(), "m": cap, "u": SMOOTH_UNITS if smooth else 0,
		"st": 1 if far_static else 0}
	var fs := sim_radius()
	if fs > 0 or _sent_fs > 0:
		msg["fs"] = fs
	return msg
## 0: Unlimited (every item within `near` moves).
var cap := 6000
var _sent_cap := -1
## Moving belt items. Unlimited (0) as a number the UPS governor's caps compare with (it may still hold
## it back while the game runs slow, as it does every distance).
const UNLIMITED := 1.0e9


## Moving belt items' Automatic (the setting -1): the cap follows the room the frames and the game
## have, a rolling value worked out in _auto() between AUTO_MIN and AUTO_MAX.
const AUTO := -1
const AUTO_MIN := 1000.0
const AUTO_MAX := 48000.0
const AUTO_START := 6000.0
static var auto_cap := AUTO_START
## Set by main.gd: Automatic is chosen, the UPS governor's hold on the cap, the governor (its UPS).
var auto := false
var updates_hold := UNLIMITED
var governor: Node = null
var _frames := PackedFloat32Array()  # frame times (ms) since the last decision
var _auto_t := 0.0
## And the server's tick: reading the moving items costs the bridge work units (about 2 us each on
## the owner's PC), which each update reports (`bi` w, set here as units a tick by belt_items.gd; -1
## before the mod says). Automatic grows the cap only while a fifth more would still fit AUTO_WORK
## units a tick, and shrinks it once the reading runs a quarter over. (With the frames and the game's
## speed alone as its guide it grew while they had room, and reading belts costs about what it reads:
## on Zenith Test at the busy belts 6,000 items took about 1,200 units a tick, 48,000 about 9,200,
## 17 ms. 0.1.2 had a fixed 6,000; standing there the bridge went from 7.1 ms a tick in 0.1.2 to 12.9
## in 0.1.3.) 1,500 a tick, about 3 ms there, is a little more than those 6,000 items.
const AUTO_WORK := 1500.0
var bridge_work := -1.0


## An update's work a tick (belt_items.gd, from bi w / p), smoothed over a few updates: with lanes
## kept, quiet lanes are checked every other update, so one update's figure goes up and down.
func heard_work(per_tick: float, loading := false) -> void:
	bridge_work = per_tick if bridge_work < 0.0 else bridge_work + (per_tick - bridge_work) * 0.25
	bridge_loading = loading


## The bridge's own bound on its belt square (belt_sim.lua: cut while the belts' work is over their share of
## the budget) in the performance log, without the icon: `covered` under `near` while it isn't loading, as
## _auto reads it, for SQUARE_HOLD_MSEC (a square growing to a distance just raised isn't a cut).
const SQUARE_HOLD_MSEC := 3000
var _cut_since := -1


func log_square() -> void:
	var sq := _budget_square()
	var cut := not bridge_loading and sq.z >= 0.0 and near > 0 and sq.z < float(near) - 0.5
	if not cut:
		_cut_since = -1
		if PerfLog.is_open("square", "square"):
			PerfLog.restore("square", "square", "back at %d tiles" % near)
		return
	if _cut_since < 0:
		_cut_since = PerfLog.now()
	if PerfLog.now() - _cut_since < SQUARE_HOLD_MSEC:
		return
	var side := str(roundi(sq.z))
	if not PerfLog.is_open("square", "square"):
		PerfLog.note("square", "square", "the bridge's belt square %s tiles", str(near), side,
			"the bridge's belt work over its share of the budget", false)
	elif sq.z < float(PerfLog.find_open("square", "square")["to"]):
		PerfLog.lower("square", "square", side)


## The bridge is still loading the square (`bs` ld): Automatic waits (its frames and the game run
## slower meanwhile, and a cap changed now drops and loads thousands of lanes again).
var bridge_loading := false


## The value a knob works with for the setting `v` (0: Unlimited, -1: Automatic's value now).
static func cap_wanted(v: float) -> float:
	if v < 0.0:
		return auto_cap
	return UNLIMITED if v <= 0.0 else v


## What is sent (`bfar` m) for a knob's value: 0 for Unlimited, else at least 500.
static func cap_of(v: float) -> int:
	if v <= 0.0 or v >= UNLIMITED:
		return 0
	return clampi(int(v), 500, 100000)
## Every item on belts read in one tick each update (settings.gd belt_smooth): sent as `u`, the
## mod's units a tick (belt_items.lua); off, the mod's own slices.
var smooth := true
const SMOOTH_UNITS := 10000000
var _sent_smooth := -1
var focus := Vector2.ZERO
## The square most recently loaded/simulated by the bridge (for Automatic cap budgeting and cut logging).
var loaded_square := Vector3(0.0, 0.0, -1.0)
## The presented handover square set by hand_over() (lane icons start at its edge; z < 0 falls back to `near` round `focus`).
var covered := Vector3(0.0, 0.0, -1.0)


func _budget_square() -> Vector3:
	return loaded_square if loaded_square.z >= 0.0 else covered
## Make each message's icons at once on the main thread (tests).
var sync := false

var _chunks := {}  # Vector2i -> Node3D (a MultiMeshInstance3D per item)
## Counts the chunks made and dropped: belt_items.gd lists built_chunks() for its jobs only when it moved.
var chunks_ver := 0
## belt_items.gd's hand-over (hand_over()): chunks whose icons stay hidden while near items still
## wait in them, and item ids whose near look isn't made yet (their icons aren't left out).
var _held := {}
var _unknown := {}
var _materials := {}  # item id -> ShaderMaterial
var _model_materials := {}  # item id -> ShaderMaterial for its far model (models())
var _lod2_model_materials := {}  # item id -> ShaderMaterial for its far LOD2 proxy box
var _own_models := {}  # item id -> [its model, the model dressed for far belts] (item_models.gd dressed)
var _steps := {}  # item id -> its model's pile step (its height), once its model is read
var _variants := {}  # item id -> how many variants its model has (2 or more), learnt with its step
var _models := false  # models() when the chunks were last made: a change makes them all again
var _models_gen := 0  # ItemModels.current_generation() when they were: a change makes them again too
var _lod_gen := 0  # ItemModels.lod_generation when they were (--item-lod-redress: landed LOD1s make them again too)
var _lod2_mode := ItemModels.lod2_mode
var _chunk_3d := {}  # Vector2i -> bool: whether the built chunk uses 3D models instead of icons
var _last_3d_focus := Vector2(INF, INF)
var _quad := QuadMesh.new()
var _height := 0.2
var _height_known := false
var _lane := LANE  # (_belt_height) the belt's pack's lane offset, belt_lane_inset.gd
var _sent := -1
var _sent_near := -1
var _pending := {}  # Vector2i -> [l, c]: the latest message per chunk not yet given to a job
## The latest message per chunk, kept while the chunk is subscribed: the mod sends a chunk's lanes
## only when they change, and a message that arrives before the chunk itself is loaded can't be
## drawn yet, so it is drawn from here when the chunk arrives (else a steady belt stayed bare).
var _latest := {}  # Vector2i -> [l, c]
## --far-static (default; =off as before): far icons are static pictures. The bridge sends a chunk once and again
## only when a belt in it is built, removed, rotated or upgraded, `bfr` asks or its slow safety refresh comes (`bfar`
## st 1, belt_items.lua far_static); a lane leaving the square keeps what the simulation last had on it
## (take_snapshots, from belt_items.gd's Job far_snap), no bridge read; each chunk's icons are kept in the chunk disk
## cache by its change count and drawn from there on a later join until the bridge's snapshot comes.
static var far_static := Switches.value("--far-static", "on") != "off"
var _raw := {}  # (far_static) Vector2i -> [l, c, h] as the bridge (or the disk cache) last gave them
## (far_static) Vector2i -> {Vector2i belt centre (1/256 tile) -> [x, y, direction, a, b, na, nb, ha, hb, unit]}: lanes
## handed over by the simulation, over the bridge's entry for the same belt until a newer `bfar` names it.
var _local := {}
var _ask := {}  # (far_static) chunks to ask the bridge for again (`bfr`)
var _ask_msec := 0
var _ask_sent_msec := {}  # Vector2i -> [msec, chunk_rev] last requested via boundary bfr
const ASK_MSEC := 1000
const ASK_CHUNK_MSEC := 3000
const ASK_MAX := 256
## Chunks that received an authoritative `bfar` since subscribe/reset (even if empty), preventing stale
## disk-cache resurrection when `bfar` arrives before `world.chunks[c]`.
var _bfar_seen := {}
## Chunks whose authoritative `bfar` arrived before `world.chunks[c]` (chunk_rev == 0), pending disk-cache write.
var _cache_pending := {}
var _orphan_msec := {}  # Vector2i -> msec first seen absent from world.chunks (bounded orphan prune)
var _prune_msec := 0
const PRUNE_MSEC := 2000
const ORPHAN_MSEC := 5000
var _ho_prev_sq := Vector3(0.0, 0.0, -1.0)
var _done: Array = []  # [chunk, buffers by item] from finished jobs, still to be made into nodes
## The tiles of each made chunk's belts that have an icon (Job.belt_tiles), what belt_items.gd's
## hand-over waits for (--far-handover=hold). A list is replaced, never changed, so jobs may share it.
var _drawn_belts := {}  # Vector2i -> PackedInt64Array
# Hardened replacement coverage follows the applied mesh, never a queued snapshot.
const MASK_SMALL := 512
const MASK_LARGE := 1024
const MASK_GROW_RADIUS := 224.0
var _packed_far := {}  # Vector2i -> PackedByteArray (32x32 R8, 128 per 1x1 icon-bearing belt tile)
var _far_splitters := {}  # Vector2i -> PackedInt32Array (flat [fx, fy, ...] in 1/256 tile)
var _packed_dirty := false
var _packed_bounds := Vector4.ZERO
var _far_mask_size := 0
var _far_texture: ImageTexture
var _far_image: Image
var _job: Job = null
var _task := -1
var _icons_wanted := {}  # item id -> name: icons for the next IconJob
var _icon_job: IconJob = null
var _icon_task := -1
## The longest a frame spent making chunks' nodes, microseconds (probes).
var worst_apply_usec := 0


## One batch of chunks' icons, worked out on a worker thread: buffers only, no nodes.
class Job:
	static var far_variants := Switches.has("--far-belt-variants=on")
	var msgs: Array = []  # [chunk, l, c, h]
	var height := 0.2
	## Far models (models()): item id -> a pile's step for items whose model is known, laid out as
	## belt_items.gd lays its models (a slight turn each, piles by the model's height, turning).
	var steps = null
	## Curved belts in the chunks: Vector2i belt centre (1/256 tile, as `l`) -> 1 turning right,
	## -1 left; their lanes' items lie along the lane's quarter circle (belt_paths.gd's arcs).
	var curves := {}
	## Far models: item id -> how many variants its model has (ItemCards.variant_count), for items with 2 or more:
	## each icon is drawn as the variant its place picks, in a MultiMesh of that variant's (key item + v VARIANT_STEP).
	var variants := {}
	## Each lane's distance from its belt's centre line: the belt's pack's (belt_lane_inset.gd), else Factorio's.
	var lane := LANE
	var curve_blend := 0.0
	var max_yaw := 0.0
	var proxy_lod2 := false
	var results: Array = []  # [chunk, {item id: PackedFloat32Array of TRANSFORM_3D + custom instances}, steps]
	static var _jnat: Object = null

	static func _job_native() -> Object:
		if _jnat == null and ClassDB.class_exists(&"WiresNative"):
			_jnat = ClassDB.instantiate(&"WiresNative")
		return _jnat

	func run() -> void:
		var nat := _job_native()
		if nat == null or msgs.is_empty():
			return
		results = nat.call(&"build_batch", msgs, height, steps, curves, variants, lane, curve_blend, max_yaw, far_variants, proxy_lod2)

	## The tiles of `l`'s belts with an item on either lane (what the far icons cover), sorted keys as
	## belt_items.gd Job.tile_key packs them (BeltDrawNative's _chunk_key).
	static func belt_tiles(l) -> PackedInt64Array:
		var nat := _job_native()
		return nat.call(&"belt_tiles", l) if nat != null else PackedInt64Array()

	## The seed of a far icon's turn (ItemCards.turn_for): its belt's centre (1/256 tile, as `l`), its
	## lane and its place on it, so it stays put while the lane's icons do.
	static func slot_seed(x: int, y: int, lane: int, j: int) -> int:
		return hash(Vector3i(x, y, lane * 4 + j))

	## `l` [x, y, direction, lane 1 item, lane 2 item, ...]; `counts` [lane 1, lane 2, ...] per
	## belt, or empty (an older mod: one icon a lane); `piles` the same for how high each lane's
	## stacks are, or empty (no stacks); `lane` each lane's distance from the belt's centre line (a pack's
	## belt_lane_offset: both lanes nearer the middle, a curve's about its middle radius). Arrays from JSON, or packed
	## from a binary frame (wire_decode.gd).
	static func build(l, counts, height: float, piles = [], steps = null, curves := {}, variants := {},
			lane_off := LANE) -> Dictionary:
		var nat := _job_native()
		if nat == null:
			return {}
		return nat.call(&"build_lanes", l, counts, height, piles, steps, curves, variants, lane_off, LaneInset.curve_blend(), ItemCards.max_yaw)

	## A point `f` (0 to 1) along a curve's lane: a quarter circle about the curve's inner corner,
	## from the edge items come in at (as belt_paths.gd's arc pieces). d: the way the belt faces (0-3
	## from north), way: 1 turning right, -1 left; lane 0 the left lane, 1 the right, `lane_off` from the middle.
	static func curve_point(at: Vector2, d: int, way: int, lane: int, f: float, lane_off := LANE) -> Vector2:
		var t := (d + 3) % 4 if way > 0 else (d + 1) % 4  # the way items come in
		var corner: Vector2 = at - AHEADS[t] * 0.5 + AHEADS[d] * 0.5
		var v: Vector2 = at - AHEADS[t] * 0.5 + RIGHTS[t] * (lane_off if lane == 1 else -lane_off) - corner
		var a := v.angle() + way * f * PI * 0.5
		var r := v.length()
		var blend := LaneInset.curve_blend()
		if blend > 0.0 and lane_off != LANE:
			# (--belt-curve-speed: on the near items' path, its radius blended towards Factorio's lane mid-curve,
			# belt_lane_inset.gd; the icons are spread evenly, so no easing along it.)
			var rt: float = (at - AHEADS[t] * 0.5 + RIGHTS[t] * (LANE if lane == 1 else -LANE) - corner).length()
			if absf(rt - r) * LaneInset.TILE >= LaneInset.CURVE_SAME:
				r += minf(blend, 1.0) * (rt - r) * LaneInset._curve_bump(f)
		return corner + Vector2(cos(a), sin(a)) * r

	## How many icons a chunk's buffers hold.
	static func icon_count(by_item: Dictionary) -> int:
		var n := 0
		for item in by_item:
			n += (by_item[item] as PackedFloat32Array).size() / STRIDE
		return n


## Item icons loaded from the install on a worker thread, past ItemIcons' cache.
class IconJob:
	var names := {}  # item id -> name
	var textures := {}  # item id -> Texture2D or null

	func run() -> void:
		for item in names:
			textures[item] = ItemIcons.load_uncached(names[item])


## --belt-lanes-dump=<file> (a diagnostic, tools/belt_quirks.py): a JSON line each time a chunk's icons
## are made ("c", "i": item id -> [icon x, z, belt x, z, ...]) or dropped ("d"), the shader's square
## and distance change ("p": [centre x, y, near, far], "held", "unknown"), and every DUMP_CAM_USEC the
## camera's whole ground view ("g": its four corners, not cut at belt_items.gd's VIEW_FAR), each with
## the time ("u", Time.get_ticks_usec, as draw.bin.apply.jsonl's).
var _dump: FileAccess = null
var _dump_cam_usec := 0
const DUMP_CAM_USEC := 250000


func _dump_line(d: Dictionary) -> void:
	d["u"] = Time.get_ticks_usec()
	_dump.store_line(JSON.stringify(d))


func _dump_cam() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return
	var vp := get_viewport().get_visible_rect().size
	var g: Array = []
	for c in [Vector2.ZERO, Vector2(vp.x, 0.0), vp, Vector2(0.0, vp.y)]:
		var ro := cam.project_ray_origin(c)
		var n := cam.project_ray_normal(c)
		var hit: Vector3
		if n.y < -1e-4 and (0.0 - ro.y) / n.y <= 4000.0:
			hit = ro + n * ((0.0 - ro.y) / n.y)
		else:
			var h := Vector2(n.x, n.z)
			h = h.normalized() if h.length() > 1e-6 else Vector2(1.0, 0.0)
			hit = Vector3(ro.x + h.x * 4000.0, 0.0, ro.z + h.y * 4000.0)
		g.append_array([snappedf(hit.x, 0.01), snappedf(hit.z, 0.01)])
	_dump_line({"g": g, "cam": [snappedf(cam.global_position.x, 0.01), snappedf(cam.global_position.y, 0.01), snappedf(cam.global_position.z, 0.01)],
		"fps": Engine.get_frames_per_second(), "process_ms": snappedf(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, 0.01)})


var _behind_connected: Object = null


func _watch_behind() -> void:
	if world == null or not is_instance_valid(world):
		return
	var bc: Variant = world.get("behind_cull")
	if bc == _behind_connected or bc == null or not is_instance_valid(bc):
		return
	_behind_connected = bc
	if bc.has_signal("chunk_visibility_changed"):
		bc.chunk_visibility_changed.connect(_on_behind_visibility)


func _behind_hidden(c: Vector2i) -> bool:
	if not ViewPriority.tight_cull or world == null or not is_instance_valid(world):
		return false
	var bc: Variant = world.get("behind_cull")
	return bc != null and is_instance_valid(bc) and bc.is_active() and bc.hidden(c)


func _on_behind_visibility(c: Vector2i, drawn: bool) -> void:
	var node: Node3D = _chunks.get(c)
	if node != null:
		node.visible = not _held.has(c) and (drawn or not _behind_hidden(c))
		if _packed_far.has(c) or _far_splitters.has(c):
			_packed_dirty = true


func _ready() -> void:
	visibility_changed.connect(_sync_far_mask)
	_watch_behind()
	for a in Switches.args():
		if a.begins_with("--belt-lanes-dump="):
			_dump = FileAccess.open(a.substr(len("--belt-lanes-dump=")), FileAccess.WRITE)
	_quad.size = Vector2(ICON, ICON)
	_quad.orientation = PlaneMesh.FACE_Y
	# The first material made with the lane shader cost 21 ms on the main thread (Godot sets the
	# shader up then; seen on a real base): made here at start-up, as model_library.gd's warm_up().
	_material(0)
	_model_material(0)
	_models_gen = ItemModels.current_generation()
	_lod_gen = ItemModels.lod_generation
	if world != null:
		world.entities_changed.connect(func(c: Vector2i) -> void:
			if not world.chunks.has(c):
				_pending.erase(c)
				_latest.erase(c)
				_raw.erase(c)
				_local.erase(c)
				_bfar_seen.erase(c)
				_cache_pending.erase(c)
				_ask.erase(c)
				_ask_sent_msec.erase(c)
				_held.erase(c)
				_orphan_msec.erase(c)
				_drop(c)
				return
			_orphan_msec.erase(c)
			if far_static:
				_entities_changed(c)
			if not _chunks.has(c) and not _pending.has(c) and _latest.has(c):
				_pending[c] = _latest[c])


func _exit_tree() -> void:
	_clear_far_mask()
	_finish()
	_finish_icons()


func reset() -> void:
	_clear_far_mask()
	_finish()
	_finish_icons()
	_icons_wanted.clear()
	_pending.clear()
	_latest.clear()
	_raw.clear()
	_local.clear()
	_ask.clear()
	_ask_sent_msec.clear()
	_bfar_seen.clear()
	_cache_pending.clear()
	_orphan_msec.clear()
	_held.clear()
	_unknown.clear()
	_drawn_belts.clear()
	_params_key.clear()
	_ho_prev_sq = Vector3(0.0, 0.0, -1.0)
	_done.clear()
	for c in _chunks.keys():
		_drop(c)
	_chunk_3d.clear()
	_last_3d_focus = Vector2(INF, INF)
	covered = Vector3(0.0, 0.0, -1.0)
	loaded_square = Vector3(0.0, 0.0, -1.0)
	_cut_since = -1
	bridge_work = -1.0
	bridge_loading = false
	_sent = -1
	_sent_near = -1
	_sent_smooth = -1
	_sent_cap = -1
	_sent_fs = -1
	fs_gov = -1
	_fs_over = 0
	_fs_under = 0
	fs_last = {}
	view_target = -1
	_view_timer = 0.0
	_view_low_for = 0.0


## Base belt distance (tiles) before UPS governor limits: view-driven target in `view` mode (ignoring
## saved 0), else `fallback_setting` in `manual` mode.
func base_belt_distance(fallback_setting: int) -> int:
	if debug_radius > 0:
		return debug_radius
	if debug_radius < 0 and (not camera_enabled or not is_view_radius()):
		return fallback_setting
	return view_target if view_target >= 0 else _view_init


## Steps the view-driven belt radius at VIEW_INTERVAL (immediately on the first valid camera); skipped
## while the 2D or space map is open. Returns true when `view_target` changed.
func step_view_radius(delta: float, cam: Camera3D, focus_at: Vector2, view_chunks: int, first_person: bool, map_open: bool) -> bool:
	if map_open or debug_radius > 0 or (debug_radius < 0 and (not camera_enabled or not is_view_radius())):
		return false
	if view_target >= 0:
		_view_timer += delta
		if _view_timer < VIEW_INTERVAL:
			return false
	var waited := _view_timer if view_target >= 0 else delta
	_view_timer = 0.0
	var max_r := maxi(ViewPriority.BELT_VIEW_MIN, view_chunks * 32)
	var want := ViewPriority.belt_radius(cam, focus_at, max_r, first_person)
	var settled := ViewPriority.belt_radius_settle(view_target, want, _view_low_for, waited)
	var next := int(settled[0])
	_view_low_for = float(settled[1])
	if next == view_target:
		return false
	view_target = next
	return true


func _process(_delta: float) -> void:
	_watch_behind()
	if auto:
		_auto(_delta)
	if not Bridge.world_ready:
		_sent = -1
	elif _sent != distance or _sent_near != draw_window() or _sent_smooth != int(smooth) or _sent_cap != cap 			or (_sent_fs != sim_radius() and (_sent_fs > 0 or sim_radius() > 0)):
		_sent = distance
		_sent_near = draw_window()
		_sent_smooth = int(smooth)
		_sent_cap = cap
		var cmd := bfar_command()
		_sent_fs = int(cmd.get("fs", -1))
		Bridge.send(cmd)
	if fullsim and Time.get_ticks_msec() - _fs_line_msec >= 1000:
		_fs_line_msec = Time.get_ticks_msec()
		fs_line = fullsim_line()
		if fs_line != "":
			print(fs_line)
	if far_static and not _ask.is_empty() and Bridge.world_ready and Time.get_ticks_msec() - _ask_msec >= ASK_MSEC:
		_ask_msec = Time.get_ticks_msec()
		var cs: Array = []
		for c: Vector2i in _ask.keys():
			cs.append(c.x)
			cs.append(c.y)
			_ask.erase(c)
			if cs.size() >= ASK_MAX * 2:
				break
		Bridge.send({"t": "bfr", "c": cs})
	var tp := Time.get_ticks_usec()
	if _task >= 0 and JobPool.task_done(_task, "lanes"):
		_finish()
	Probing.add("bl_finish", tp)
	tp = Time.get_ticks_usec()
	if _task < 0 and not _pending.is_empty():
		_start()
	Probing.add("bl_start", tp)
	tp = Time.get_ticks_usec()
	if _icon_task >= 0 and WorkerThreadPool.is_task_completed(_icon_task):
		_finish_icons()
	if _icon_task < 0 and not _icons_wanted.is_empty():
		_start_icons()
	Probing.add("bl_icons", tp)
	tp = Time.get_ticks_usec()
	if _done.is_empty():
		FrameBudget.waiting(&"lanes", 0)
	else:
		var t0 := Time.get_ticks_usec()
		var allow := FrameBudget.grant(&"lanes")
		if allow > 0:
			_apply_some(allow)
		FrameBudget.spent(&"lanes", Time.get_ticks_usec() - t0, _done.size())
	Probing.add("bl_apply", tp)
	tp = Time.get_ticks_usec()
	_follow_models()
	Probing.add("bl_follow", tp)
	tp = Time.get_ticks_usec()
	if _models and far_3d_dist >= 0.0 and hand_over_centre().distance_squared_to(_last_3d_focus) > 16.0:
		_last_3d_focus = hand_over_centre()
		for c in _chunks:
			if _want_chunk_3d(c) != bool(_chunk_3d.get(c, false)) and _latest.has(c) and not _pending.has(c):
				_pending[c] = _latest[c]
	# Only when what they say changed: three parameters on every item's material every frame (each
	# queues the material's uniforms to be sent again), while the square moves once an update.
	if [hand_over_centre(), near_edge(), distance, far_3d_dist, ItemCards.lod_blend, ItemModels.lod2_mode, _materials.size(), _model_materials.size(), _lod2_model_materials.size(), _own_models.size()] != _params_key:
		_set_params()
	if _packed_dirty:
		_sync_far_mask()
	Probing.add("bl_params", tp)
	var now_pm := Time.get_ticks_msec()
	if now_pm - _prune_msec >= PRUNE_MSEC:
		_prune_msec = now_pm
		_prune_orphans(now_pm)
	if _dump != null and Time.get_ticks_usec() - _dump_cam_usec >= DUMP_CAM_USEC:
		_dump_cam_usec = Time.get_ticks_usec()
		_dump_cam()
		_dump.flush()


## Automatic: once a second, from the frames' time over the last second or two (their slowest
## tenth) against the frame's budget (16.7 ms, or the FPS cap's when it is lower) and the game's
## UPS: room to spare raises the cap a fifth, frames running long or the game slowing lowers it a
## fifth. Not while a game loads (its frames are long for other reasons).
func _auto(delta: float) -> void:
	if not Bridge.world_ready or bridge_loading:
		_frames.clear()
		_auto_t = 0.0
		return
	_frames.append(delta * 1000.0)
	_auto_t += delta
	if _auto_t < 1.0 or _frames.size() < 20:
		return
	_auto_t = 0.0
	var sorted := _frames.duplicate()
	sorted.sort()
	var slow := sorted[int(sorted.size() * 0.9)]
	_frames.clear()
	var budget := 1000.0 / 60.0
	if Engine.max_fps > 0 and Engine.max_fps < 60:
		budget = 1000.0 / Engine.max_fps
	var ups := float(governor.get("ups")) if governor != null and is_instance_valid(governor) else 0.0
	var was := auto_cap
	# And it grows only while it is what stops the reading (the mod's square, bi fr, inside the belt
	# item distance): in an empty stretch it grew to 48,000 for nothing, and the first busy belts after
	# it were read 100,000 units at once (a 673 ms tick on Zenith Test).
	var sq := _budget_square()
	var binding := sq.z < 0.0 or sq.z < float(near) - 0.5
	var why := ""
	if slow > budget * 1.05 or (ups > 0.0 and ups < 57.0) or bridge_work > AUTO_WORK * 1.25:
		auto_cap = maxf(auto_cap * 0.8, AUTO_MIN)
		why = ("frames at %.1f ms" % slow) if slow > budget * 1.05 else (("game at %.1f UPS" % ups) if ups > 0.0 and ups < 57.0
			else "the bridge's belt work at %d units a tick" % roundi(bridge_work))
	elif slow < budget * 0.8 and (ups <= 0.0 or ups >= 59.0) and bridge_work * 1.2 <= AUTO_WORK and binding:
		auto_cap = minf(auto_cap * 1.2, AUTO_MAX)
	if auto_cap != was:
		cap = cap_of(minf(auto_cap, updates_hold))
	log_auto(why, binding)


## Automatic's cap in the performance log (perf_log.gd), without the icon (it moves all the time by design):
## one entry on a cut under half its start, the lowest kept, restored once back over half. The cap grows
## back only while it binds, so on a base with few belts in reach it can stay low at 60 UPS for good with
## every item still moving: the entry ends once it hasn't bound for AUTO_FREE_MSEC ("held" would be untrue
## there; a ceiling worded as held back forever reads as a lasting cut), and a new one opens if it binds
## again while under half. Called on each decision (`why` the cut's reason, "" when none).
const AUTO_FREE_MSEC := 5000
static var _auto_free_since := -1


static func log_auto(why: String, binding := true) -> void:
	var half := AUTO_START * 0.5
	var open := PerfLog.find_open("belts", "auto")
	if auto_cap >= half:
		_auto_free_since = -1
		if not open.is_empty():
			PerfLog.restore("belts", "auto", "back over %d" % int(half))
		return
	if why == "" and not binding:
		if open.is_empty():
			return
		if _auto_free_since < 0:
			_auto_free_since = PerfLog.now()
		if PerfLog.now() - _auto_free_since >= AUTO_FREE_MSEC:
			_auto_free_since = -1
			PerfLog.finish("belts", "auto", "nothing held back now, every belt item in reach moves under %d" % int(auto_cap))
		return
	_auto_free_since = -1
	if open.is_empty():
		PerfLog.note("belts", "auto", "moving belt items (Automatic) %s", str(int(AUTO_START)), str(int(auto_cap)),
			why if why != "" else "the belt items in reach are more than it", false)
	elif auto_cap < float(open["to"]):
		PerfLog.lower("belts", "auto", str(int(auto_cap)))


func apply_lod_quality(quality: String, custom_distance := 0.0) -> void:
	if _far_3d_cli or _far_3d_debug:
		return
	var want: float
	if custom_distance > 0.0:
		want = clampf(custom_distance, 12.0, 240.0)
	elif ModelLods.old_low_lod and quality.to_lower() == "low":
		want = 32.0
	else:
		want = float(FAR_3D_BY_QUALITY.get(quality.to_lower(), 48.0))
	if is_equal_approx(far_3d_dist, want):
		return
	far_3d_dist = want
	for c in _chunks:
		if _want_chunk_3d(c) != bool(_chunk_3d.get(c, false)) and _latest.has(c) and not _pending.has(c):
			_pending[c] = _latest[c]


func _rebuild_chunk_sync(c: Vector2i) -> void:
	var m: Array = _latest[c]
	var use_3d := _want_chunk_3d(c)
	var use_steps := use_3d or (_models and ItemModels.item_geom_lod and ItemModels.lod2_mode == "proxy")
	var curves := {}
	_curves_of(c, curves)
	if use_steps and protos != null:
		var l = m[0]
		for i in range(0, l.size() - 4, 5):
			for lane in 2:
				var item := int(l[i + 3 + lane])
				if item == 0 or _steps.has(item):
					continue
				var name := protos.item_name(item)
				if name != "" and ItemModels.ready(name):
					var mesh := ItemModels.mesh_for(name)
					if mesh != null:
						_steps[item] = clampf(mesh.get_aabb().size.y, 0.03, 0.2)
						var nv := ItemModels.variant_count(name)
						if nv >= 2:
							_variants[item] = nv
	var nat := _native()
	var mask: PackedByteArray = nat.call(&"far_tile_mask", c, m[0]) if nat != null else PackedByteArray()
	var splitters: PackedInt32Array = nat.call(&"far_splitters", m[0]) if nat != null else PackedInt32Array()
	_make(c, Job.build(m[0], m[1], _belt_height(), m[2] if m.size() > 2 else [],
		_steps if use_steps else null, curves, _variants if (use_3d and far_belt_variants) else {}, _lane),
		use_3d, Job.belt_tiles(m[0]), mask, splitters)


## Applies live debug-menu changes to far belt item settings.
func apply_debug_far_settings(dist_changed := false, rebuild_all := false) -> void:
	if rebuild_all:
		for m: ShaderMaterial in _model_materials.values():
			_mat_sent.erase(m)
		for m: ShaderMaterial in _lod2_model_materials.values():
			_mat_sent.erase(m)
		for pair_v: Variant in _own_models.values():
			var pair: Array = pair_v
			for om: ShaderMaterial in ItemModels.surface_materials(pair[1]):
				_mat_sent.erase(om)
		_model_materials.clear()
		_lod2_model_materials.clear()
		_own_models.clear()
		_steps.clear()
		_variants.clear()
		_params_key.clear()
		_models = models()
		_lod2_mode = ItemModels.lod2_mode
		_last_3d_focus = hand_over_centre()
		for c in _latest.keys():
			if sync:
				_rebuild_chunk_sync(c)
			else:
				_pending[c] = _latest[c]
	elif dist_changed:
		for c in _chunks.keys():
			if _want_chunk_3d(c) != bool(_chunk_3d.get(c, false)) and _latest.has(c):
				if sync:
					_rebuild_chunk_sync(c)
				else:
					_pending[c] = _latest[c]


func set_far_3d_dist(d: float, debug_override := true) -> void:
	_far_3d_debug = debug_override
	far_3d_dist = d
	apply_debug_far_settings(true, false)


func _want_chunk_3d(c: Vector2i) -> bool:
	if not _models:
		return false
	if far_3d_dist < 0.0:
		return true
	if far_3d_dist == 0.0:
		return false
	var f := hand_over_centre()
	var x0 := float(c.x * 32)
	var z0 := float(c.y * 32)
	var dx := maxf(x0 - f.x, maxf(0.0, f.x - (x0 + 32.0)))
	var dz := maxf(z0 - f.y, maxf(0.0, f.y - (z0 + 32.0)))
	var limit := far_3d_dist + FAR_3D_HYSTERESIS if bool(_chunk_3d.get(c, false)) else far_3d_dist
	return dx * dx + dz * dz <= limit * limit


## Items in 3D turned models on or off, or an item's model file changed with the packs
## (ItemModels.generation): every chunk is made again (an int compare otherwise).
func _follow_models() -> void:
	var gen := ItemModels.current_generation() if ItemModels.kinds_follow else _models_gen
	var mode := ItemModels.lod2_mode
	var lod_gen := ItemModels.lod_generation if ItemModels.kinds_follow else _lod_gen
	if _models == models() and _models_gen == gen and _lod2_mode == mode and _lod_gen == lod_gen:
		return
	_models = models()
	_models_gen = gen
	_lod_gen = lod_gen
	_lod2_mode = mode
	_last_3d_focus = hand_over_centre()
	_steps.clear()  # (a pile's step is its model's height: read again from the new one)
	_variants.clear()
	var nat := _native()
	for c in _latest:
		if sync:
			var m: Array = _latest[c]
			var use_3d := _want_chunk_3d(c)
			var use_steps := use_3d or (_models and ItemModels.item_geom_lod and _lod2_mode == "proxy")
			var mask: PackedByteArray = nat.call(&"far_tile_mask", c, m[0]) if nat != null else PackedByteArray()
			var splitters: PackedInt32Array = nat.call(&"far_splitters", m[0]) if nat != null else PackedInt32Array()
			_make(c, Job.build(m[0], m[1], _belt_height(), m[2] if m.size() > 2 else [], _steps if use_steps else null, {}, {}, _lane), use_3d, Job.belt_tiles(m[0]), mask, splitters)
		else:
			_pending[c] = _latest[c]


## Whether nearby 3D belt items have exhausted ItemCards.model_cap (updated by belt_items.gd).
static var near_3d_exhausted := false


func set_near_3d_exhausted(v: bool) -> void:
	if near_3d_exhausted == v:
		return
	near_3d_exhausted = v
	_follow_models()


## Far belts' items drawn as their small models: Items in 3D is on and either
## All (`model_cap < 0`) or nearby 3D items have not exhausted `model_cap`.
static func models() -> bool:
	return ItemCards.use_models and (ItemCards.model_cap < 0 or (ItemCards.model_cap > 0 and not near_3d_exhausted))


## Every icon material's square and distance (an item belt_items.gd doesn't draw yet: no square).
## What _set_params last set: [centre, edge, distance, far_3d_dist, lod_blend, lod2_mode, materials, model materials, lod2 materials, own models].
var _params_key: Array = []
var _mat_sent := {}  # ShaderMaterial -> [focus, near, far, vcull, fade_on, f0, f1]


func _sync_mat_params(m: ShaderMaterial, target_shader: Shader, centre: Vector2, near_val: float, far_val: float,
		vcull_val: bool, has_fade: bool, fade_on: bool, f0: float, f1: float) -> void:
	if target_shader != null and m.shader != target_shader:
		m.shader = target_shader
	var prev: Variant = _mat_sent.get(m)
	if prev is Array:
		var p := prev as Array
		if has_fade:
			if bool(p[4]) != fade_on:
				m.set_shader_parameter("lod_fade_albedo", fade_on)
				p[4] = fade_on
			if not is_equal_approx(float(p[5]), f0):
				m.set_shader_parameter("lod_fade_start", f0)
				p[5] = f0
			if not is_equal_approx(float(p[6]), f1):
				m.set_shader_parameter("lod_fade_end", f1)
				p[6] = f1
		if not (p[0] as Vector2).is_equal_approx(centre):
			m.set_shader_parameter("focus", centre)
			p[0] = centre
		if not is_equal_approx(float(p[1]), near_val):
			m.set_shader_parameter("near", near_val)
			p[1] = near_val
		if not is_equal_approx(float(p[2]), far_val):
			m.set_shader_parameter("far", far_val)
			p[2] = far_val
		if bool(p[3]) != vcull_val:
			m.set_shader_parameter("vcull", vcull_val)
			p[3] = vcull_val
		return
	if has_fade:
		m.set_shader_parameter("lod_fade_albedo", fade_on)
		m.set_shader_parameter("lod_fade_start", f0)
		m.set_shader_parameter("lod_fade_end", f1)
	m.set_shader_parameter("focus", centre)
	m.set_shader_parameter("near", near_val)
	m.set_shader_parameter("far", far_val)
	m.set_shader_parameter("vcull", vcull_val)
	_mat_sent[m] = [centre, near_val, far_val, vcull_val, fade_on, f0, f1]


func _clear_far_mask() -> void:
	if _far_texture != null or _packed_bounds != Vector4.ZERO:
		RenderingServer.global_shader_parameter_set(&"f3d_v2_far_bounds", Vector4.ZERO)
		RenderingServer.global_shader_parameter_set(&"f3d_v2_far_mask", null)
	_packed_bounds = Vector4.ZERO
	_far_mask_size = 0
	_far_texture = null
	_far_image = null
	_packed_far.clear()
	_far_splitters.clear()
	_packed_dirty = false


func _sync_far_mask() -> void:
	var nat := _native()
	var reach := float(distance) - 1.0  # leave room for far fragment culling
	var has_any := not _packed_far.is_empty() or not _far_splitters.is_empty()
	var enabled := v2_far_yield and nat != null and covered.z >= 0.0 and reach > covered.z and has_any and is_inside_tree() and is_visible_in_tree()
	var bounds := Vector4(covered.x, covered.y, covered.z, reach) if enabled else Vector4.ZERO
	if bounds == _packed_bounds and not _packed_dirty:
		return
	var centre := Vector2i(floori(bounds.x / 32.0), floori(bounds.y / 32.0))
	var old := Vector2i(floori(_packed_bounds.x / 32.0), floori(_packed_bounds.y / 32.0))
	var want_size := MASK_LARGE if bounds.z > MASK_GROW_RADIUS else MASK_SMALL
	var need_tex := enabled and (
		_packed_dirty or centre != old or _packed_bounds.w <= 0.0
		or want_size != _far_mask_size
		or (bounds != _packed_bounds and not _far_splitters.is_empty())
	)
	if need_tex:
		var buf: PackedByteArray = nat.call(&"compose_far_mask", _packed_far, _far_splitters, _chunks, _held, covered, reach)
		if buf.size() != want_size * want_size:
			return
		var img: Image = Image.create_from_data(want_size, want_size, false, Image.FORMAT_R8, buf)
		if img == null or img.is_empty():
			return
		if _far_texture == null or _far_mask_size != want_size:
			_far_texture = ImageTexture.create_from_image(img)
			_far_mask_size = want_size
			RenderingServer.global_shader_parameter_set(&"f3d_v2_far_mask", _far_texture)
		else:
			_far_texture.update(img)
		_far_image = img
	if bounds != _packed_bounds:
		RenderingServer.global_shader_parameter_set(&"f3d_v2_far_bounds", bounds)
		_packed_bounds = bounds
	_packed_dirty = false


func _set_params() -> void:
	_sync_far_mask()
	var centre := hand_over_centre()
	var edge := near_edge()
	_params_key = [centre, edge, distance, far_3d_dist, ItemCards.lod_blend, ItemModels.lod2_mode, _materials.size(), _model_materials.size(), _lod2_model_materials.size(), _own_models.size()]
	if _dump != null:
		var held: Array = []
		for c in _held:
			held.append_array([c.x, c.y])
		_dump_line({"p": [centre.x, centre.y, edge, float(distance)], "held": held, "unknown": _unknown.keys()})
	var model_shader := Looks.shader_for(LaneModelShader if belt_lane_vcull else ItemModels.LaneModelCutShader)
	var vcull_on_sh := Looks.shader_for(LaneModelShader)
	var vcull_off_sh := Looks.shader_for(ItemModels.LaneModelCutShader)
	var fade_on := ItemModels.lod2_mode == "proxy" and ItemCards.lod_blend and far_3d_dist > 0.0
	var f0 := far_3d_dist * 0.75 if fade_on else 0.0
	var f1 := far_3d_dist if fade_on else 0.0
	var far_val := float(distance)
	for mats: Dictionary in [_materials, _model_materials, _lod2_model_materials]:
		var target_shader: Shader = model_shader if mats != _materials else null
		for item in mats:
			var m: ShaderMaterial = mats[item]
			var has_fade := mats == _model_materials and bool(m.get_meta(&"has_tex_fade", false))
			var near_val := -1.0 if _unknown.has(ItemCards.item_of(int(item))) else edge
			_sync_mat_params(m, target_shader, centre, near_val, far_val, belt_lane_vcull, has_fade, fade_on, f0, f1)
	for item in _own_models:
		var pair: Array = _own_models[item]
		var near_val := -1.0 if _unknown.has(ItemCards.item_of(int(item))) else edge
		for m: ShaderMaterial in ItemModels.surface_materials(pair[1]):
			var am: Variant = m.get_shader_parameter("alpha_mode")
			var target: Shader = model_shader if ((am == null or int(am) == 0) and (m.shader == vcull_on_sh or m.shader == vcull_off_sh)) else null
			_sync_mat_params(m, target, centre, near_val, far_val, belt_lane_vcull, false, false, 0.0, 0.0)


func _chunk_boundary_dist(c: Vector2i, centre: Vector2, edge: float) -> float:
	var cx := float(c.x) * 32.0 + 16.0
	var cy := float(c.y) * 32.0 + 16.0
	return absf(maxf(absf(cx - centre.x), absf(cy - centre.y)) - edge)


func _is_boundary_chunk(c: Vector2i, centre: Vector2, edge: float) -> bool:
	var x0 := float(c.x * 32)
	var y0 := float(c.y * 32)
	var near_x := maxf(x0 - centre.x, maxf(0.0, centre.x - (x0 + 32.0)))
	var near_y := maxf(y0 - centre.y, maxf(0.0, centre.y - (y0 + 32.0)))
	var far_x := maxf(absf(x0 - centre.x), absf(x0 + 32.0 - centre.x))
	var far_y := maxf(absf(y0 - centre.y), absf(y0 + 32.0 - centre.y))
	var min_d := maxf(near_x, near_y)
	var max_d := maxf(far_x, far_y)
	return max_d >= edge - 2.0 and min_d <= edge + 32.0


## Applies up to `limit` already-built boundary chunks from `_done` (capped at <= 1 ms) right before
## `covered` moves past them, avoiding multi-frame empty strips when moving across the handover edge.
func _flush_boundary_done(centre: Vector2, edge: float, limit := 4) -> void:
	if _done.is_empty():
		return
	var start_us := Time.get_ticks_usec()
	var applied := 0
	var idx := 0
	while idx < _done.size() and applied < limit:
		if applied > 0 and Time.get_ticks_usec() - start_us >= 1000:
			break
		var r: Array = _done[idx]
		var c: Vector2i = r[0]
		if world != null and not world.chunks.has(c):
			_done.remove_at(idx)
			continue
		if not _is_boundary_chunk(c, centre, edge):
			idx += 1
			continue
		var by_item: Dictionary = r[1]
		var use_3d := (bool(r[3]) if r.size() > 3 else _models) and _models
		var use_proxy := (not use_3d) and _models and ItemModels.item_geom_lod and ItemModels.lod2_mode == "proxy"
		var ready_now := true
		var relay := false
		for key in by_item:
			var item := ItemCards.item_of(int(key))
			if (use_3d or use_proxy) and _models and protos != null:
				var iname := protos.item_name(item)
				if not ItemModels.ready(iname):
					ready_now = false
				elif not _steps.has(item):
					var mesh := ItemModels.mesh_for(iname)
					if mesh != null:
						_steps[item] = clampf(mesh.get_aabb().size.y, 0.03, 0.2)
						var nv := ItemModels.variant_count(iname)
						if nv >= 2:
							_variants[item] = nv
				if _steps.has(item) and (r.size() < 3 or r[2] == null or not (r[2] as Dictionary).has(item)):
					relay = true
			if not _materials.has(item):
				var iname2 := protos.item_name(int(item)) if protos != null else ""
				if iname2 == "" or ItemIcons.is_cached(iname2):
					_material(int(item))
				else:
					ready_now = false
					if _icon_job == null or not _icon_job.names.has(item):
						_icons_wanted[item] = iname2
		if not ready_now:
			idx += 1
			continue
		_done.remove_at(idx)
		if relay:
			if _latest.has(c):
				_pending[c] = _latest[c]
			continue
		_make(c, by_item, use_3d,
			r[4] if r.size() > 4 else PackedInt64Array(),
			r[5] if r.size() > 5 else PackedByteArray(),
			r[6] if r.size() > 6 else PackedInt32Array())
		applied += 1


## Ensures chunks along the exposed handover perimeter are warmed from `_latest`, disk cache, or a
## rate-limited `bfr` when the near square moves or shrinks (preventing blank strips after eviction/reversal).
func _check_exposed_boundary(square: Vector3) -> void:
	if world == null or square.z < 0.0 or distance <= 0:
		return
	var moved := _ho_prev_sq.z < 0.0 \
		or Vector2(square.x, square.y).distance_squared_to(Vector2(_ho_prev_sq.x, _ho_prev_sq.y)) >= 4.0 \
		or square.z < _ho_prev_sq.z - 0.5
	if not moved:
		return
	_ho_prev_sq = square
	var edge := square.z
	var min_cx := floori((square.x - edge - 32.0) / 32.0)
	var max_cx := floori((square.x + edge + 32.0) / 32.0)
	var min_cy := floori((square.y - edge - 32.0) / 32.0)
	var max_cy := floori((square.y + edge + 32.0) / 32.0)
	var in_min_cx := floori((square.x - maxf(0.0, edge - 32.0)) / 32.0)
	var in_max_cx := floori((square.x + maxf(0.0, edge - 32.0)) / 32.0)
	var in_min_cy := floori((square.y - maxf(0.0, edge - 32.0)) / 32.0)
	var in_max_cy := floori((square.y + maxf(0.0, edge - 32.0)) / 32.0)
	var now_msec := Time.get_ticks_msec()
	for cy in range(min_cy, max_cy + 1):
		for cx in range(min_cx, max_cx + 1):
			if edge > 64.0 and cx > in_min_cx and cx < in_max_cx and cy > in_min_cy and cy < in_max_cy:
				continue
			var c := Vector2i(cx, cy)
			if not world.chunks.has(c) or _chunks.has(c) or _pending.has(c):
				continue
			if _latest.has(c):
				_pending[c] = _latest[c]
				continue
			if not far_static or _bfar_seen.has(c) or _raw.has(c) or _local.has(c) or _held.has(c):
				continue
			var cv: Object = world.chunks[c]
			var ents_v: Variant = cv.get("entities") if cv != null else null
			if not (ents_v is Dictionary) or (ents_v as Dictionary).is_empty():
				continue
			var rv := world.chunk_rev(c)
			var kept: Array = world.far_cache_get(c)
			if rv != 0 and kept.size() >= 4 and int(kept[0]) == rv:
				_raw[c] = [kept[1], kept[2], kept[3]]
				_compose(c, false)
			else:
				var prev_ask: Variant = _ask_sent_msec.get(c)
				var already_same_rev := prev_ask is Array and int((prev_ask as Array)[1]) == rv and rv != 0
				var cool := not (prev_ask is Array) or now_msec - int((prev_ask as Array)[0]) >= ASK_CHUNK_MSEC
				if not already_same_rev and cool:
					_ask[c] = true
					_ask_sent_msec[c] = [now_msec, rv]


## Prunes orphaned chunk snapshots/caches that arrived after chunk unsubscribe and never loaded in world.chunks.
## Chunks present in `world.chunks` stay alive even while shader-discarded behind the near square.
func _prune_orphans(now_msec: int) -> void:
	if world == null:
		return
	var total := _raw.size() + _latest.size() + _local.size() + _bfar_seen.size() + _cache_pending.size() + _ask_sent_msec.size()
	if total <= 64 and _orphan_msec.is_empty():
		return
	var centre := hand_over_centre()
	var max_d := maxf(float(distance), 128.0) + 96.0
	var seen_unloaded := {}
	for d: Dictionary in [_raw, _latest, _local, _bfar_seen, _cache_pending, _ask_sent_msec]:
		for ck: Variant in d.keys():
			var c: Vector2i = ck
			if not world.chunks.has(c):
				seen_unloaded[c] = true
	for c: Vector2i in _orphan_msec.keys():
		if world.chunks.has(c) or not seen_unloaded.has(c):
			_orphan_msec.erase(c)
	for c: Vector2i in seen_unloaded:
		var cx := float(c.x) * 32.0 + 16.0
		var cy := float(c.y) * 32.0 + 16.0
		var far_out := maxf(absf(cx - centre.x), absf(cy - centre.y)) > max_d
		if not far_out:
			if not _orphan_msec.has(c):
				_orphan_msec[c] = now_msec
				continue
			if now_msec - int(_orphan_msec[c]) < ORPHAN_MSEC:
				continue
		_pending.erase(c)
		_latest.erase(c)
		_raw.erase(c)
		_local.erase(c)
		_bfar_seen.erase(c)
		_cache_pending.erase(c)
		_ask.erase(c)
		_ask_sent_msec.erase(c)
		_held.erase(c)
		_orphan_msec.erase(c)
		_drop(c)


## Called by belt_items.gd in the frame its job's result is drawn: the square its items cover,
## the chunks where items still wait for their icons, and the kinds it doesn't draw yet.
func hand_over(square: Vector3, held: Dictionary, unknown: Array) -> void:
	covered = square
	log_square()
	var was := _held
	_held = held
	if was != held:
		_packed_dirty = true
	for c in was:
		if not held.has(c) and _chunks.has(c):
			(_chunks[c] as Node3D).visible = not _behind_hidden(c)
	for c in held:
		if _chunks.has(c):
			(_chunks[c] as Node3D).visible = false
	_unknown = {}
	for item in unknown:
		_unknown[int(item)] = true
	if square.z >= 0.0:
		_flush_boundary_done(hand_over_centre(), near_edge())
		_check_exposed_boundary(square)
	_set_params()


## The chunks whose icons are made (for belt_items.gd's job: items wait only where there are none).
func built_chunks() -> Dictionary:
	var out := {}
	for c in _chunks:
		out[c] = true
	return out


## (belt_items.gd --far-handover=hold) The made chunks among `chunks` -> their belts' tiles with icons.
func tiles_for(chunks: Dictionary) -> Dictionary:
	var out := {}
	for c in chunks:
		if _chunks.has(c):
			out[c] = _drawn_belts.get(c, PackedInt64Array())
	return out


## Recovery item log. Uses the same sorted tile keys as the actual handoff.
## Each row bit x marks an icon-bearing belt at origin + (x, row) in a visible
## chunk, BEFORE the shader cut [cx, cy, near, far]. No GPU readback.
func truth_coverage(rects: Array[Rect2]) -> Dictionary:
	var at := focus
	if not rects.is_empty() and rects[0].size.x <= 20.0 and rects[0].size.y <= 20.0:
		at = rects[0].get_center()
	var origin := Vector2i(at.floor()) - Vector2i(10, 10)
	var last := origin + Vector2i(19, 19)
	var rows := PackedInt32Array()
	rows.resize(20)
	for cy in range(origin.y >> 5, (last.y >> 5) + 1):
		for cx in range(origin.x >> 5, (last.x >> 5) + 1):
			var c := Vector2i(cx, cy)
			var chunk: Node3D = _chunks.get(c)
			if chunk == null or not chunk.is_visible_in_tree():
				continue
			var tiles: PackedInt64Array = _drawn_belts.get(c, PackedInt64Array())
			if tiles.is_empty():
				continue
			for y in range(maxi(origin.y, cy * 32), mini(last.y + 1, cy * 32 + 32)):
				for x in range(maxi(origin.x, cx * 32), mini(last.x + 1, cx * 32 + 32)):
					var key := ((x & 0xffffffff) << 32) ^ (y & 0xffffffff)
					var index := tiles.bsearch(key)
					if index < tiles.size() and tiles[index] == key:
						rows[y - origin.y] |= 1 << (x - origin.x)
	var centre := hand_over_centre()
	return {
		"u": Time.get_ticks_usec(),
		"requested": [focus.x, focus.y, _sent_near],
		"loaded": [loaded_square.x, loaded_square.y, loaded_square.z],
		"presented": [covered.x, covered.y, covered.z],
		"cut": [centre.x, centre.y, near_edge(), distance],
		"unknown": _unknown.size(),
		"origin": [origin.x, origin.y],
		"far_rows": Array(rows),
	}


## Where lane icons start: belts whose centre is this far or further from hand_over_centre() in x or
## y (the square's half side, as the mod picks the belts it reads: belt_items.lua find_band).
func near_edge() -> float:
	if covered.z >= 0.0:
		return covered.z
	return maxf(0.0, float(draw_window()) - NEAR_OVERLAP)


## The centre of that square.
func hand_over_centre() -> Vector2:
	return Vector2(covered.x, covered.y) if covered.z >= 0.0 else focus


## Chunks waiting for a job or to be made into nodes (tests, probes).
func waiting() -> int:
	return _pending.size() + _done.size() + (_job.msgs.size() if _job != null else 0)


## `bfar` {cx, cy, l: [x, y, direction, lane 1 item, lane 2 item, ...], c: [lane 1 count, ...]}.
## Kept for the next job; a newer message for the same chunk replaces it.
## A message's list as JSON's Array or a binary frame's packed one (wire_decode.gd); [] when it is neither.
static func _list(v: Variant) -> Variant:
	return v if v is Array or v is PackedInt32Array or v is PackedInt64Array else []


func handle(msg: Dictionary) -> void:
	var c := Vector2i(int(msg.get("cx", 0)), int(msg.get("cy", 0)))
	var l: Variant = _list(msg.get("l"))
	var counts: Variant = _list(msg.get("c"))
	var piles: Variant = _list(msg.get("h"))
	_bfar_seen[c] = true
	_ask.erase(c)
	if not far_static:
		_set_chunk(c, l, counts, piles)
		return
	if l.is_empty():
		_raw.erase(c)
	else:
		_raw[c] = [l, counts, piles]
	# In standard static mode (not fullsim), the bridge's `bfar` reads every belt in chunk `c`, so it
	# supersedes all local handover entries (including belts that became empty and are omitted from `l`).
	# In fullsim mode, `far_read` skips belts strictly inside `covered`, so preserve only strictly-inside entries.
	if not fullsim:
		_local.erase(c)
	else:
		var loc: Dictionary = _local.get(c, {})
		if not loc.is_empty():
			for i in range(0, l.size() - 4, 5):
				loc.erase(Vector2i(int(l[i]), int(l[i + 1])))
			if not loc.is_empty():
				var inner := maxf(0.0, covered.z - 1.0)
				for pos: Vector2i in loc.keys():
					if covered.z < 0.0 or maxf(absf(float(pos.x) / 256.0 - covered.x), absf(float(pos.y) / 256.0 - covered.y)) >= inner:
						loc.erase(pos)
			if loc.is_empty():
				_local.erase(c)
	_compose(c)


## (far_static) A loaded chunk changed: handed-over lanes of belts no longer there go; a chunk the bridge hasn't
## sent yet is drawn from the disk cache if its copy has the chunk's change count.
func _entities_changed(c: Vector2i) -> void:
	var ents: Dictionary = world.chunks[c].entities
	var loc: Dictionary = _local.get(c, {})
	if not loc.is_empty():
		var gone := false
		for pos: Vector2i in loc.keys():
			if not ents.has(int((loc[pos] as Array)[9])):
				loc.erase(pos)
				gone = true
		if loc.is_empty():
			_local.erase(c)
		if gone:
			_compose(c)
	if _cache_pending.has(c):
		var rv_p := world.chunk_rev(c)
		if rv_p != 0:
			_cache_pending.erase(c)
			if _latest.has(c):
				var cur_m: Array = _latest[c]
				var cur_l: Variant = cur_m[0]
				var cur_c: Variant = cur_m[1]
				var cur_h: Variant = cur_m[2] if cur_m.size() > 2 else PackedInt32Array()
				world.far_cache_put(c, [] if cur_l.is_empty() else [rv_p, PackedInt32Array(cur_l), PackedInt32Array(cur_c), PackedInt32Array(cur_h)])
			else:
				world.far_cache_put(c, [])
	if not _bfar_seen.has(c) and not _raw.has(c) and not _local.has(c) and not _latest.has(c):
		var rv := world.chunk_rev(c)
		var kept: Array = world.far_cache_get(c)
		if rv != 0 and kept.size() >= 4 and int(kept[0]) == rv:
			_raw[c] = [kept[1], kept[2], kept[3]]
			_compose(c, false)


## (--far-snap-fast, on; =off as before) take_snapshots looks a lane's record up among its chunk's loaded neighbours
## found once a call per chunk, and an unknown summary asks without the lookup: the same entries and asks. A fly's
## hand-over of thousands of lanes in unloaded chunks cost 9-18 ms in one frame on 9 chunk lookups a lane.
static var snap_fast := Switches.value("--far-snap-fast", "on") != "off"


## (far_static) Lanes that left the square, as the simulation last had them (belt_items.gd Job far_snap: [key, kind,
## xm, ym, item, icons, pile] a lane): each belt's entry in its chunk's far icons; a lane not known asks the bridge.
func take_snapshots(snap: PackedInt64Array) -> void:
	if not far_static or world == null:
		return
	var nat := _native()
	if nat == null:
		return
	var tp := Time.get_ticks_usec()
	var composed: Dictionary = nat.call(&"take_snapshots", snap, world.chunks, _raw, _local, _ask, snap_fast)
	Probing.add("bl_snap_loop", tp)
	tp = Time.get_ticks_usec()
	for cc: Vector2i in composed:
		var arr: Array = composed[cc]
		var l: PackedInt32Array = arr[0]
		var counts: PackedInt32Array = arr[1]
		var piles: PackedInt32Array = arr[2]
		_set_chunk(cc, l, counts, piles)
		var rv := world.chunk_rev(cc)
		if rv != 0:
			world.far_cache_put(cc, [] if l.is_empty() else [rv, l, counts, piles])
	Probing.add("bl_snap_compose", tp)


## (far_static) A chunk's icons: the bridge's lanes but where the simulation handed lanes over since, those; kept
## on disk with the chunk's change count (`store`).
func _compose(c: Vector2i, store := true) -> void:
	var raw: Array = _raw.get(c, [])
	var loc: Dictionary = _local.get(c, {})
	var l: Variant = raw[0] if not raw.is_empty() else PackedInt32Array()
	var counts: Variant = raw[1] if not raw.is_empty() else PackedInt32Array()
	var piles: Variant = raw[2] if not raw.is_empty() else PackedInt32Array()
	if not loc.is_empty():
		var nat := _native()
		if nat != null:
			var arr: Array = nat.call(&"compose_chunk", raw, loc)
			l = arr[0]
			counts = arr[1]
			piles = arr[2]
	_set_chunk(c, l, counts, piles)
	if store and world != null:
		var rv := world.chunk_rev(c)
		if rv != 0:
			world.far_cache_put(c, [] if l.is_empty() else [rv, PackedInt32Array(l), PackedInt32Array(counts), PackedInt32Array(piles)])
			_cache_pending.erase(c)
		else:
			_cache_pending[c] = true


## A chunk's lanes to draw (`bfar`'s l, c, h).
func _set_chunk(c: Vector2i, l, counts, piles) -> void:
	if l.is_empty():
		_latest.erase(c)
	else:
		_latest[c] = [l, counts, piles]
	if sync:
		var use_3d := _want_chunk_3d(c)
		var nat := _native()
		var mask: PackedByteArray = nat.call(&"far_tile_mask", c, l) if nat != null else PackedByteArray()
		var splitters: PackedInt32Array = nat.call(&"far_splitters", l) if nat != null else PackedInt32Array()
		_make(c, Job.build(l, counts, _belt_height(), piles, null, {}, {}, _lane), use_3d, Job.belt_tiles(l), mask, splitters)
		return
	_pending[c] = [l, counts, piles]


## Just over the belt model's top, once the model is made (on a worker thread: making it here at
## start-up cost 5-15 ms on the main thread); a little under it until then.
func _belt_height() -> float:
	if not _height_known and ModelLibrary.ready("transport-belt"):
		_height_known = true
		var belt := ModelLibrary.mesh_for("transport-belt")
		if belt != null:
			var pack := ModelPacks.pack_of(ModelLibrary.source_of("transport-belt"))
			_height = LaneInset.item_height(pack, belt.get_aabb().end.y, 0.03)
			_lane = LaneInset.wanted(pack)
	return _height


static var start_sliced := Switches.on("--belt-lanes-start-sliced")
const START_USEC := 1000


func _start() -> void:
	var job := Job.new()
	job.height = _belt_height()
	job.lane = _lane
	job.curve_blend = LaneInset.curve_blend()
	job.max_yaw = ItemCards.max_yaw
	job.proxy_lod2 = _models and ItemModels.item_geom_lod and ItemModels.lod2_mode == "proxy"
	if _models:
		job.steps = _steps.duplicate()
		job.variants = _variants.duplicate()
	# The chunks' curves are read here on the main thread (every entity of each chunk): a job takes
	# what fits START_USEC (at least one chunk), the rest the next job. --belt-lanes-start-sliced=off: all.
	var t0 := Time.get_ticks_usec()
	var keys: Array = _pending.keys()
	if start_sliced and keys.size() > 1:
		var centre := hand_over_centre()
		var edge := near_edge()
		var sort_fn := func(a: Vector2i, b: Vector2i) -> bool:
			return _chunk_boundary_dist(a, centre, edge) < _chunk_boundary_dist(b, centre, edge)
		keys.sort_custom(sort_fn)
	var took: Array = []
	for ck: Variant in keys:
		var c: Vector2i = ck
		if start_sliced and not took.is_empty() and Time.get_ticks_usec() - t0 > START_USEC:
			break
		var m: Array = _pending[c]
		_curves_of(c, job.curves)
		job.msgs.append([c, m[0], m[1], m[2] if m.size() > 2 else [], _want_chunk_3d(c)])
		took.append(c)
	if took.size() == _pending.size():
		_pending.clear()
	else:
		for c in took:
			_pending.erase(c)
	_job = job
	_task = JobPool.task(job.run, JobPool.NEAR, "belt lanes", job, "lanes")


## A chunk's curved belts into `out` (Job.curves).
func _curves_of(c: Vector2i, out: Dictionary) -> void:
	if world == null or not world.chunks.has(c):
		return
	for r: WorldMirror.Rec in world.chunks[c].entities.values():
		var shape = r.extra.get("s") if r.extra != null else null
		if shape is String and (shape == "l" or shape == "r"):
			out[Vector2i(roundi(r.pos.x * 256.0), roundi(r.pos.y * 256.0))] = 1 if shape == "r" else -1


## Waits for the running job and queues what it made (deduplicating superseded entries for the same chunk).
func _finish() -> void:
	if _task < 0:
		return
	JobPool.task_finish(_task, "lanes")
	_task = -1
	var results: Array = _job.results
	_job = null
	if _done.is_empty():
		_done.append_array(results)
		return
	var idx_by_c := {}
	for i in _done.size():
		idx_by_c[(_done[i] as Array)[0]] = i
	for res_v: Variant in results:
		var res: Array = res_v
		var c: Vector2i = res[0]
		if idx_by_c.has(c):
			_done[int(idx_by_c[c])] = res
		else:
			idx_by_c[c] = _done.size()
			_done.append(res)


func _start_icons() -> void:
	ItemIcons.prepare_for_threads()
	_icon_job = IconJob.new()
	_icon_job.names = _icons_wanted
	_icons_wanted = {}
	_icon_task = RtMarks.add_task(_icon_job.run, false, "belt lane icons")


func _finish_icons() -> void:
	if _icon_task < 0:
		return
	WorkerThreadPool.wait_for_task_completion(_icon_task)
	_icon_task = -1
	for item in _icon_job.textures:
		ItemIcons.store(_icon_job.names[item], _icon_job.textures[item])
		_material(int(item))
	_icon_job = null


## Makes finished chunks' nodes for up to `usec`, at least one chunk. Since `_finish()` deduplicates `_done`
## per chunk, chunks waiting on IconJob do not head-of-line block ready chunks at the handover boundary.
func _apply_some(usec: int) -> void:
	var start := Time.get_ticks_usec()
	var made := 0
	var idx := 0
	while idx < _done.size():
		# Not one more chunk's icons than fit (its typical cost, FrameBudget.item_est; --budget-predict=off: the clock alone).
		if not FrameBudget.fits(start, usec, made, FrameBudget.item_est(&"lanes")):
			return
		var r: Array = _done[idx]
		var rc: Vector2i = r[0]
		if world != null and not world.chunks.has(rc):
			_done.remove_at(idx)
			continue
		var by_item: Dictionary = r[1]
		var use_3d := (bool(r[3]) if r.size() > 3 else _models) and _models
		var use_proxy := (not use_3d) and _models and ItemModels.item_geom_lod and ItemModels.lod2_mode == "proxy"
		var missing := false
		var relay := false
		for key in by_item:
			var item := ItemCards.item_of(int(key))
			if (use_3d or use_proxy) and _models and protos != null:
				var name := protos.item_name(item)
				if not ItemModels.ready(name):
					missing = true  # its model is read on a thread meanwhile
				elif not _steps.has(item):
					var mesh := ItemModels.mesh_for(name)
					if mesh != null:
						_steps[item] = clampf(mesh.get_aabb().size.y, 0.03, 0.2)
						var nv := ItemModels.variant_count(name)
						if nv >= 2:
							_variants[item] = nv
				if _steps.has(item) and (r.size() < 3 or r[2] == null or not (r[2] as Dictionary).has(item)):
					relay = true  # laid out before its model was known: again, as a model
			if not _materials.has(item):
				var name := protos.item_name(int(item)) if protos != null else ""
				if name == "" or ItemIcons.is_cached(name):
					_material(int(item))
				else:
					missing = true
					if _icon_job == null or not _icon_job.names.has(item):
						_icons_wanted[item] = name
		if missing:
			idx += 1
			continue
		_done.remove_at(idx)
		if relay:
			if _latest.has(rc):
				_pending[rc] = _latest[rc]
			continue
		var tm := Time.get_ticks_usec()
		_make(rc, by_item, use_3d,
			r[4] if r.size() > 4 else PackedInt64Array(),
			r[5] if r.size() > 5 else PackedByteArray(),
			r[6] if r.size() > 6 else PackedInt32Array())
		FrameBudget.note_item(&"lanes", Time.get_ticks_usec() - tm)
		made += 1
		var spent := Time.get_ticks_usec() - start
		worst_apply_usec = maxi(worst_apply_usec, spent)
		if spent >= usec:
			return


func _make(c: Vector2i, by_item: Dictionary, use_3d := true, belts := PackedInt64Array(),
		packed := PackedByteArray(), splitters := PackedInt32Array()) -> void:
	var had := _chunks.has(c)
	_drop(c, false)
	if by_item.is_empty() or (world != null and not world.chunks.has(c)):
		if had:
			chunks_ver += 1
		return
	_drawn_belts[c] = belts
	if packed.size() == 1024:
		_packed_far[c] = packed
		_packed_dirty = true
	if splitters.size() >= 2:
		_far_splitters[c] = splitters
		_packed_dirty = true
	_chunk_3d[c] = use_3d and _models
	var use_proxy := (not use_3d) and _models and ItemModels.item_geom_lod and ItemModels.lod2_mode == "proxy"
	var node := Node3D.new()
	node.name = "Lanes %d,%d" % [c.x, c.y]
	for key in by_item:
		var buf: PackedFloat32Array = by_item[key]
		var item := ItemCards.item_of(int(key))
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		var model: Mesh = null
		if (use_3d or use_proxy) and _models and protos != null:
			model = ItemModels.mesh_for(protos.item_name(item), ItemCards.variant_of(int(key)))
		var drawn: Mesh = _quad
		var draw_own := false
		if model != null:
			if use_proxy:
				drawn = ItemModels.lod2_mesh(model)
			elif ItemModels.item_geom_lod:
				drawn = ItemModels.lod_mesh_soon(model)
			elif ItemModels.has_own(model) and ItemModels.item_lod and ItemModels.needs_lod(model):
				drawn = ItemModels.simple_mesh(model)
			else:
				drawn = model
			draw_own = ItemModels.has_own(drawn) and drawn == model
			if draw_own:
				drawn = _own_model(int(key), model)
		mm.mesh = drawn
		mm.instance_count = buf.size() / STRIDE
		mm.buffer = buf
		var inst := MultiMeshInstance3D.new()
		inst.multimesh = mm
		if not draw_own:
			inst.material_override = _model_material(int(key), drawn, model) if model != null else _material(item)
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		node.add_child(inst)
	node.visible = not _held.has(c) and not _behind_hidden(c)
	add_child(node)
	if _dump != null:
		var icons := {}
		for item in by_item:
			var buf: PackedFloat32Array = by_item[item]
			var flat: Array = icons.get(str(ItemCards.item_of(int(item))), [])  # (an item's variants: one entry)
			for k in range(0, buf.size(), STRIDE):
				flat.append_array([snappedf(buf[k + 3], 0.01), snappedf(buf[k + 11], 0.01), snappedf(buf[k + 12], 0.01), snappedf(buf[k + 13], 0.01)])
			icons[str(ItemCards.item_of(int(item)))] = flat
		_dump_line({"c": [c.x, c.y], "i": icons})
	if not had:
		chunks_ver += 1
	_chunks[c] = node


## How many lane icons a chunk has (tests).
func icons_in(c: Vector2i) -> int:
	var node: Node3D = _chunks.get(c)
	var n := 0
	if node != null:
		for inst in node.get_children():
			n += (inst as MultiMeshInstance3D).multimesh.instance_count
	return n


func _drop(c: Vector2i, count := true) -> void:
	_chunk_3d.erase(c)
	_drawn_belts.erase(c)
	if _packed_far.erase(c):
		_packed_dirty = true
	if _far_splitters.erase(c):
		_packed_dirty = true
	var node: Node3D = _chunks.get(c)
	if node != null:
		FreeLater.node(node)
		_chunks.erase(c)
		if count:
			chunks_ver += 1
		if _dump != null:
			_dump_line({"d": [c.x, c.y]})


## A kind's model material (one per kind, shared by its MultiMeshes): a modeller's item model with a
## picture drawn with it, as the modeller made it (item_models.gd material_for).
func _model_material(item: int, model: Mesh = null, source: Mesh = null) -> ShaderMaterial:
	var src_mesh := source if source != null else model
	var is_lod2 := ItemModels.is_lod2(model)
	var cache := _lod2_model_materials if is_lod2 else _model_materials
	var dropped_uv := model != null and model.has_meta(ItemModels.LOD1_NO_UV_META)
	var src_tex := ItemModels.lod_picture(src_mesh) if src_mesh != null else null
	var tex: Texture2D = null if dropped_uv else src_tex
	var exp_val := ItemModels._lod_exposure(src_mesh, model)
	var want_shader := Looks.shader_for(LaneModelShader if belt_lane_vcull else ItemModels.LaneModelCutShader)
	var want_pbr := ItemModels.pbr_material(src_mesh)
	if cache.has(item):
		var had: ShaderMaterial = cache[item]
		if had.shader == want_shader \
				and had.get_meta(&"src_mesh", null) == src_mesh \
				and had.get_meta(&"drawn_mesh", null) == model \
				and bool(had.get_meta(&"pbr_full", false)) == far_item_pbr_full:
			return had
		_mat_sent.erase(had)
	var m := ShaderMaterial.new()
	m.shader = want_shader
	m.set_meta(&"src_mesh", src_mesh)
	m.set_meta(&"drawn_mesh", model)
	m.set_meta(&"pbr_full", far_item_pbr_full)
	m.set_shader_parameter("exposure", exp_val)
	if tex != null:
		m.set_shader_parameter("picture", tex)
		ItemModels.ModelTextures.set_nearest(m, "picture", tex)
		m.set_shader_parameter("use_picture", true)
	else:
		m.set_shader_parameter("use_picture", false)
	var stats := ItemModels.lod_stats(src_mesh) if src_mesh != null else {}
	var is_own_src := src_mesh != null and ItemModels.has_own(src_mesh)
	var has_em := not stats.is_empty() and bool(stats["has_emission"]) and (is_lod2 or not ItemModels.is_simple(model))
	if want_pbr != null:
		if far_item_pbr_full and tex != null and not is_lod2:
			ItemModels.set_pbr(m, src_mesh)
			if not ItemModels.has_tangents(model):
				m.set_shader_parameter("use_tangent", false)
		else:
			m.set_shader_parameter("pbr", true)
			m.set_shader_parameter("pbr_roughness", float(stats["eff_roughness"]))
			m.set_shader_parameter("pbr_metallic", float(stats["eff_metallic"]))
			if is_own_src or has_em:
				m.set_shader_parameter("use_own_rm", true)
			if has_em:
				m.set_shader_parameter("emission", stats["eff_emission"])
				m.set_shader_parameter("emission_energy", float(stats["eff_emission_energy"]))
	elif is_own_src:
		m.set_shader_parameter("use_own_rm", true)
		m.set_shader_parameter("pbr_roughness", float(stats["eff_roughness"]))
		m.set_shader_parameter("pbr_metallic", float(stats["eff_metallic"]))
		if has_em:
			m.set_shader_parameter("emission", stats["eff_emission"])
			m.set_shader_parameter("emission_energy", float(stats["eff_emission_energy"]))
	var fade_on_m := false
	var fade_s_m := 0.0
	var fade_e_m := 0.0
	if not is_lod2 and tex != null and not stats.is_empty():
		var tm: Color = stats["tex_mean"]
		fade_on_m = ItemModels.lod2_mode == "proxy" and ItemCards.lod_blend and far_3d_dist > 0.0
		fade_s_m = far_3d_dist * 0.75 if fade_on_m else 0.0
		fade_e_m = far_3d_dist if fade_on_m else 0.0
		m.set_shader_parameter("lod_fade_albedo", fade_on_m)
		m.set_shader_parameter("lod_albedo_mean", Vector3(tm.r, tm.g, tm.b))
		m.set_shader_parameter("lod_fade_start", fade_s_m)
		m.set_shader_parameter("lod_fade_end", fade_e_m)
		m.set_meta(&"has_tex_fade", true)
	var centre_m := hand_over_centre()
	var near_m := near_edge()
	var far_m := float(distance)
	m.set_shader_parameter("focus", centre_m)
	m.set_shader_parameter("near", near_m)
	m.set_shader_parameter("far", far_m)
	m.set_shader_parameter("vcull", belt_lane_vcull)
	_mat_sent[m] = [centre_m, near_m, far_m, belt_lane_vcull, fade_on_m, fade_s_m, fade_e_m]
	cache[item] = m
	return m


## An own-look item model (item_models.gd has_own) dressed for far belts: its surfaces each with its file's
## material, as the lane model shader draws it (one per kind; _set_params keeps their square and distance).
func _own_model(item: int, model: Mesh) -> Mesh:
	var base_shader := LaneModelShader if belt_lane_vcull else ItemModels.LaneModelCutShader
	if _own_models.has(item):
		var had: Array = _own_models[item]
		if had[0] == model:
			return had[1]
		for om: ShaderMaterial in ItemModels.surface_materials(had[1]):
			_mat_sent.erase(om)
	var dressed := ItemModels.dressed(model, base_shader)
	var centre_m := hand_over_centre()
	var near_m := near_edge()
	var far_m := float(distance)
	for m: ShaderMaterial in ItemModels.surface_materials(dressed):
		m.set_shader_parameter("focus", centre_m)
		m.set_shader_parameter("near", near_m)
		m.set_shader_parameter("far", far_m)
		m.set_shader_parameter("vcull", belt_lane_vcull)
		_mat_sent[m] = [centre_m, near_m, far_m, belt_lane_vcull, false, 0.0, 0.0]
	_own_models[item] = [model, dressed]
	return dressed


func _material(item: int) -> ShaderMaterial:
	if _materials.has(item):
		return _materials[item]
	var m := ShaderMaterial.new()
	m.shader = LaneShader
	var name := protos.item_name(item) if protos != null else ""
	var tex := ItemIcons.texture_for(name) if name != "" else null
	if tex != null:
		m.set_shader_parameter("icon", tex)
	var centre_m := hand_over_centre()
	var near_m := near_edge()
	var far_m := float(distance)
	m.set_shader_parameter("focus", centre_m)
	m.set_shader_parameter("near", near_m)
	m.set_shader_parameter("far", far_m)
	m.set_shader_parameter("vcull", belt_lane_vcull)
	_mat_sent[m] = [centre_m, near_m, far_m, belt_lane_vcull, false, 0.0, 0.0]
	_materials[item] = m
	return m
