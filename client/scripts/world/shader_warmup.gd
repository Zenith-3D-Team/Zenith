extends Node3D
## Uses the world's shaders once while the client starts (--warm-shaders=loaded|all|off; loaded). A shader's
## variants compile on worker threads from when it is loaded, and the first material that uses it waits
## for them to finish (the renderer updates the material on the main thread): on a join at -62,-26 the
## first item kind drawn as a model waited 53 ms, the first robot 120 ms (two shaders), the first chunk's
## clutter 100-115 ms (its kinds' two or three shaders), the character 59 ms, each in the frame it
## appeared, on a 4-core PC also running the server and the belt worker. Here each shader gets a material
## on a tiny box and on a one-instance MultiMesh in the tree for WARM_FRAMES frames, and the ground's own
## vertex layout its two materials, so the waits and the surfaces' pipeline precompiles happen before the
## world shows. `loaded`: the shaders the scripts preloaded (the world's); `all`: every spatial shader in
## res://shaders, which loads about fifteen more (effects, ghosts, passes) and had the worker threads
## compiling their variants for half a minute into the join, starving the models, clutter and terrain
## jobs (the world appeared 29 s late, the belts' first load took 80 s); off: nothing. The shaders used
## stay loaded.

const Workers := preload("res://scripts/world/workers.gd")
const Visuals := preload("res://scripts/world/visuals.gd")
const TerrainMesher := preload("res://scripts/world/terrain_mesher.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const TreeImpostor := preload("res://scripts/world/tree_impostor.gd")
const Switches := preload("res://scripts/switches.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")

const WARM_FRAMES := 4
const STAGED_WARM_FRAMES := 2
const SAFE_HEAVY_HOLD_FRAMES := 3
const DIR := "res://shaders"
const MAX_ACTIVE_BATCHES := 2
const WARM_MAX_ACTIVE := 12
const COLD_MAX_ACTIVE_MIN := 1
const COLD_MAX_ACTIVE_MAX := 2
const FAST_WARM_MAX_ACTIVE := 24
const FAST_COLD_MAX_ACTIVE_MIN := 4
const FAST_COLD_MAX_ACTIVE_MAX := 12
const HEAVY_WEIGHT_THRESHOLD := 25.0
const SAFE_STALL_SHORT_MS := 50
const SAFE_STALL_LONG_MS := 120
const MAX_CONSECUTIVE_BREATHERS := 2
## --warm-ahead=on (default): a cold/`all` warm-up asks for every shader's threaded load at the start, so
## all their versions compile on the pool side by side; each item's nodes are made hidden as its shader
## arrives (up to AHEAD_PER_FRAME a frame, within the budget), so their pipelines are built in the background,
## then shown AHEAD_REVEAL_PER_FRAME a frame for STAGED_WARM_FRAMES frames and freed. `off` = the paced
## look-ahead above (1-2 shaders ahead in safe mode). R&D benchmark, cold driver: 106.7 -> 62.4 s.
const AHEAD_PER_FRAME := 4
const AHEAD_REVEAL_PER_FRAME := 4
## Items whose shader failed or needs no nodes (null batches) let go per frame; shaders still loading are
## stepped over without counting (the list is short).
const AHEAD_SKIPS_PER_FRAME := 16
## Threaded loads a Skip left in flight (`stop_staged`) collected per frame once they have finished.
const LEFT_COLLECT_PER_FRAME := 4
## Share of an item's weight counted when its shader arrives (the rest when it has been shown and freed).
const AHEAD_ARRIVE_SHARE := 0.85

## Screen-space, post-effect, or overlay shaders that never draw with MultiMeshInstance3D.
const PLAIN_ONLY_SHADERS := {
	"cloud_shadows.gdshader": true,
	"god_rays.gdshader": true,
	"remote_fog.gdshader": true,
	"smog.gdshader": true,
	"cinematic_grade.gdshader": true,
	"look_reactive_clear.gdshader": true,
	"decorative_bake.gdshader": true,
	"ground_mark.gdshader": true,
	"ground_overlay.gdshader": true,
}

## Shaders whose custom vertex formats are warmed directly in `_ItemKind.SPECIAL`.
const SPECIAL_MESH_SHADERS := {
	"terrain.gdshader": true,
	"terrain_old.gdshader": true,
	"terrain_shore.gdshader": true,
	"water.gdshader": true,
	"far_merged.gdshader": true,
	"far_tree_crown.gdshader": true,
	"far_tree_impostor.gdshader": true,
}

## Shadow-only shaders already warmed with exact vertex formats and SHADOWS_ONLY in RenderWarm._setup_shadow_passes().
const SHADOW_ONLY_SHADERS := {
	"item_shadow.gdshader": true,
	"shadow_stand_in.gdshader": true,
	"shadow_stand_in_leaf.gdshader": true,
}

enum _ItemKind { SHADER, STANDARD, SPECIAL }


class _WorkItem:
	var kind: int
	var path: String
	var label: String
	var weight: float
	var is_heavy: bool

	func _init(k: int, p: String, l: String, w: float = 1.0, heavy: bool = false) -> void:
		kind = k
		path = p
		label = l
		weight = w
		is_heavy = heavy


class _ActiveBatch:
	var node: Node3D
	var label: String
	var weight: float
	var is_heavy: bool
	var hold_frames: int
	var frames := 0

	func _init(n: Node3D, l: String = "", w: float = 1.0, heavy: bool = false, hold: int = STAGED_WARM_FRAMES) -> void:
		node = n
		label = l
		weight = w
		is_heavy = heavy
		hold_frames = hold


static var mode := _mode()
static var compile_mode := _compile_mode()
static var warm_ahead := _warm_ahead_mode()  # "on" | "off" (--warm-ahead=)
static var shaders: Array[Shader] = []  # kept: a shader freed would compile again on its next use
static var warmed_msec := -1  # how long the set-up took (--stutter-probe prints it)
static var handled_by_boot := false  # true when boot screen ran begin_staged() before main._ready()
## Set by the boot screen's Skip: what the menu's background warm-up (menu_warmup.gd) has left to do
## ("shaders_left", "render_left", "include_all", "dirs", "warmup_ran"); emptied when it finishes.
static var boot_skip := {}
## Shader loads a Skip left in flight (path -> true): never waited on. A later staged warm-up adopts them
## (`_adopt_left`), else `_collect_left` takes them a few a frame from the tree once they have finished.
static var left_loading := {}
static var _left_tree: SceneTree = null
static var _left_cb := Callable()

var done_count := 0
var total_count := 0
var completed_weight := 0.0
var total_weight := 0.0
var current_label := ""
var max_active_batches := MAX_ACTIVE_BATCHES
var background_throttle := false
## --warm-ahead: "" when paced, else "arrive" (shaders arriving, items made hidden) then "show".
var warm_phase := ""
var arrived_count := 0
var shown_count := 0

var _frames := 0
var _staged := false
var _staged_done := false
var _include_all := false
var _safe_mode := true
var _budget_ms := 25
var _staged_t0 := 0
var _baseline_pipelines := 0
var _last_process_msec := 0
var _cooldown_frames := 0
var _breather_streak := 0
var _had_work_last_frame := false
var _queue: Array[_WorkItem] = []
var _queue_idx := 0
var _preload_idx := 0
var _threaded_paths := {}
var _active_batches: Array[_ActiveBatch] = []
var _shared_box: BoxMesh
var _ahead := false
var _pending: Array[_WorkItem] = []
var _hidden: Array[_ActiveBatch] = []
var _pending_shaders := 0  # SHADER items still in _pending (STANDARD/SPECIAL wait for 0)
## --warm-ahead request counts (the "(ahead)" log lines): threaded loads asked for, shaders already in the
## resource cache (loaded with the main scene's scripts), loads adopted from a Skip, requests refused.
var ahead_requested := 0
var ahead_cached := 0
var ahead_adopted := 0
var ahead_refused := 0
## Frame gaps seen by the staged warm-up (its finish line prints them): worst, frames over 250 ms.
var worst_frame_ms := 0
var frames_over_250 := 0
var _gap_last_msec := 0


static func _mode() -> String:
	for a in Switches.args():
		if a.begins_with("--warm-shaders="):
			return a.substr(15)
	return "loaded"


static func _compile_mode() -> String:
	for a in Switches.args():
		if a.begins_with("--shader-compile="):
			var v := a.substr(17).to_lower()
			if v == "fast" or v == "old":
				return v
	return "safe"


static func _warm_ahead_mode() -> String:
	for a in Switches.args():
		if a.begins_with("--warm-ahead="):
			return "off" if a.substr(13).to_lower() == "off" else "on"
	return "on"


## True when a staged warm-up with these settings asks for every shader at once (--warm-ahead).
static func uses_ahead(include_all: bool, budget_ms: int) -> bool:
	return include_all and budget_ms > 0 and warm_ahead != "off" and compile_mode != "old"


static func is_safe_compile() -> bool:
	return compile_mode != "fast" and compile_mode != "old"


## Collects spatial/world `.gdshader` paths from `res://shaders` (and recursively from `extra_dirs`
## when `include_all` is true), skipping uncached `*_old.gdshader` files, deduplicated and sorted.
static func collect_paths(include_all: bool, extra_dirs: Array = []) -> Array[String]:
	var seen := {}
	_scan_shader_dir(DIR, include_all, false, seen)
	if include_all:
		for raw_dir in extra_dirs:
			var d: String = str(raw_dir).replace("\\", "/")
			if d.ends_with("/") and not d.ends_with("://"):
				d = d.trim_suffix("/")
			if d != "" and DirAccess.dir_exists_absolute(d):
				_scan_shader_dir(d, true, true, seen)
	var out: Array[String] = []
	for key in seen.keys():
		out.append(str(key))
	out.sort()
	return out


static func _scan_shader_dir(dir: String, include_all: bool, recursive: bool, seen: Dictionary) -> void:
	for f in DirAccess.get_files_at(dir):
		var file_name: String = f.trim_suffix(".remap")
		if not file_name.ends_with(".gdshader"):
			continue
		var path: String = dir.path_join(file_name)
		if file_name.ends_with("_old.gdshader") and not ResourceLoader.has_cached(path):
			continue
		if not include_all and not ResourceLoader.has_cached(path):
			continue
		seen[path] = true
	if recursive:
		for sub in DirAccess.get_directories_at(dir):
			if not sub.begins_with("."):
				_scan_shader_dir(dir.path_join(sub), include_all, true, seen)


static func _pipeline_total() -> int:
	var total := 0
	for m in [
		Performance.PIPELINE_COMPILATIONS_CANVAS,
		Performance.PIPELINE_COMPILATIONS_MESH,
		Performance.PIPELINE_COMPILATIONS_SURFACE,
		Performance.PIPELINE_COMPILATIONS_DRAW,
		Performance.PIPELINE_COMPILATIONS_SPECIALIZATION,
	]:
		total += int(Performance.get_monitor(m))
	return total


## Puts the warm-up under `parent` (and returns it), or nothing when off, handled by boot, or done already.
static func start(parent: Node) -> Node3D:
	if handled_by_boot or mode == "off" or warmed_msec >= 0:
		return null
	var node := new()
	node.name = "ShaderWarmup"
	parent.add_child(node)
	return node


## Starts time-sliced shader warm-up under `parent`, returning the node so callers can track progress.
static func begin_staged(parent: Node, include_all: bool, extra_dirs: Array = [], budget_ms: int = 25) -> Node3D:
	return _create_staged(parent, collect_paths(include_all, extra_dirs), include_all, budget_ms)


## Starts time-sliced warm-up for incremental delta shaders plus already-cached shaders.
static func begin_staged_delta(parent: Node, delta_paths: PackedStringArray, extra_dirs: Array = [], budget_ms: int = 25) -> Node3D:
	var seen := {}
	for p: String in collect_paths(false, extra_dirs):
		seen[p] = true
	for raw_p: String in delta_paths:
		var p := str(raw_p).replace("\\", "/")
		if p == "" or p.get_file().ends_with("_old.gdshader") and not ResourceLoader.has_cached(p):
			continue
		if FileAccess.file_exists(p):
			seen[p] = true
	var paths: Array[String] = []
	for key in seen.keys():
		paths.append(str(key))
	paths.sort()
	return _create_staged(parent, paths, false, budget_ms)


static func _create_staged(parent: Node, paths: Array[String], include_all: bool, budget_ms: int) -> Node3D:
	var node := new()
	node.name = "ShaderWarmup"
	node._staged = true
	node._include_all = include_all
	var safe := is_safe_compile()
	node._safe_mode = safe
	node._budget_ms = budget_ms
	if budget_ms <= 0:
		node.max_active_batches = MAX_ACTIVE_BATCHES
	elif include_all:
		if safe:
			node.max_active_batches = clampi(OS.get_processor_count() / 4, COLD_MAX_ACTIVE_MIN, COLD_MAX_ACTIVE_MAX)
		else:
			node.max_active_batches = clampi(OS.get_processor_count() / 2, FAST_COLD_MAX_ACTIVE_MIN, FAST_COLD_MAX_ACTIVE_MAX)
	else:
		node.max_active_batches = WARM_MAX_ACTIVE if safe else FAST_WARM_MAX_ACTIVE
	node._staged_t0 = Time.get_ticks_msec()
	node._baseline_pipelines = _pipeline_total()
	node._shared_box = _box_mesh()
	var inc_cache := {}
	var shader_items: Array[_WorkItem] = []
	for p in paths:
		var info := _estimate_shader_info(p, inc_cache)
		var w := float(info.get("weight", 1.0))
		var heavy := bool(info.get("heavy", false))
		shader_items.append(_WorkItem.new(_ItemKind.SHADER, p, p.get_file().trim_suffix(".gdshader"), w, heavy))
	if safe and include_all:
		shader_items = _interleave_heavy(shader_items)
	for item in shader_items:
		node._queue.append(item)
	node._queue.append(_WorkItem.new(_ItemKind.STANDARD, "", "Standard materials", 12.0, false))
	var special_bytes := 0
	for sp in [
		"res://shaders/terrain.gdshader",
		"res://shaders/terrain_shore.gdshader",
		"res://shaders/water.gdshader",
		"res://shaders/far_merged.gdshader",
		"res://shaders/far_tree_crown.gdshader",
	]:
		special_bytes += _expanded_bytes(sp, inc_cache, {})
	var special_weight := maxf(HEAVY_WEIGHT_THRESHOLD, float(special_bytes) / 4096.0)
	node._queue.append(_WorkItem.new(_ItemKind.SPECIAL, "", "Terrain & far chunks", special_weight, true))
	node.total_count = node._queue.size()
	var tw := 0.0
	for item in node._queue:
		tw += item.weight
	node.total_weight = tw
	node._ahead = uses_ahead(include_all, budget_ms)
	if node._ahead:
		node.warm_phase = "arrive"
		node._pending = node._queue.duplicate()
		for item in node._pending:
			if item.kind == _ItemKind.SHADER:
				node._pending_shaders += 1
		node._request_all()
		print("Shader warm-up (ahead): %d shaders, %d threaded loads requested, %d already in the cache, %d adopted from a Skip, %d refused" % [
			node._pending_shaders, node.ahead_requested, node.ahead_cached, node.ahead_adopted, node.ahead_refused])
	else:
		node._request_lookahead()
	parent.add_child(node)
	return node


func is_done() -> bool:
	return _staged_done if _staged else _frames > WARM_FRAMES


func progress_fraction() -> float:
	if _staged_done:
		return 1.0
	if total_weight > 0.0:
		return clampf(completed_weight / total_weight, 0.0, 1.0)
	return float(done_count) / float(maxi(1, total_count))


func pipelines_compiled() -> int:
	return maxi(0, _pipeline_total() - _baseline_pipelines)


## Ends a staged warm-up early (the boot screen's Skip): no more items start. Shader loads that have
## finished are collected; those still loading on worker threads are not waited on (with --warm-ahead
## that can be every shader, seconds of a frozen screen): they go to `left_loading`, land in the
## resource cache on their own, and are adopted by the next staged warm-up or collected a few a frame
## once finished. Returns how many were collected. Pipelines already handed to the driver finish there.
func stop_staged() -> int:
	var collected := 0
	var left := 0
	var t0 := Time.get_ticks_msec()
	var hidden_n := _hidden.size()
	for path in _threaded_paths.keys():
		var p := str(path)
		var status := ResourceLoader.load_threaded_get_status(p)
		if status == ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(p)
			collected += 1
		elif status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			left_loading[p] = true
			left += 1
	_threaded_paths.clear()
	if not left_loading.is_empty() and is_inside_tree():
		_watch_left(get_tree())
	# --warm-ahead: the hidden items and those still showing go now, nothing waits for a shader any more.
	for b in _hidden + _active_batches:
		if is_instance_valid(b.node):
			if b.node.get_parent() == self:
				remove_child(b.node)
			b.node.queue_free()
	_hidden.clear()
	_active_batches.clear()
	_pending.clear()
	_queue_idx = _queue.size()
	_preload_idx = _queue.size()
	_staged_done = true
	set_process(false)
	if _ahead:
		print("Shader warm-up stopped (ahead, %s): %d loads collected, %d left loading, %d hidden items freed in %d ms" % [
			warm_phase, collected, left, hidden_n, Time.get_ticks_msec() - t0])
	return collected


## Collects (never waits on) the loads a Skip left in flight: those finished or failed, up to `max_n`.
## Returns how many are still loading.
static func collect_left(max_n: int = LEFT_COLLECT_PER_FRAME) -> int:
	var n := 0
	for path in left_loading.keys():
		if n >= max_n:
			break
		var p := str(path)
		var status := ResourceLoader.load_threaded_get_status(p)
		if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			continue
		if status == ResourceLoader.THREAD_LOAD_LOADED:
			var s := ResourceLoader.load_threaded_get(p) as Shader
			if s != null and not shaders.has(s):
				shaders.append(s)  # kept, as the warm-up keeps the shaders it used
		left_loading.erase(p)
		n += 1
	if left_loading.is_empty():
		_unwatch_left()
	return left_loading.size()


static func _watch_left(tree: SceneTree) -> void:
	if tree == null or _left_tree != null:
		return
	_left_tree = tree
	_left_cb = func() -> void:
		collect_left()
	tree.process_frame.connect(_left_cb)


static func _unwatch_left() -> void:
	if _left_tree != null and is_instance_valid(_left_tree) and _left_cb.is_valid() \
			and _left_tree.process_frame.is_connected(_left_cb):
		_left_tree.process_frame.disconnect(_left_cb)
	_left_tree = null
	_left_cb = Callable()


## A load a Skip left in flight becomes this warm-up's own (same path, same token), not asked for twice.
func _adopt_left(path: String) -> bool:
	if not left_loading.has(path):
		return false
	left_loading.erase(path)
	if left_loading.is_empty():
		_unwatch_left()
	var status := ResourceLoader.load_threaded_get_status(path)
	if status == ResourceLoader.THREAD_LOAD_IN_PROGRESS or status == ResourceLoader.THREAD_LOAD_LOADED:
		_threaded_paths[path] = true
		return true
	return false


static func _has_render_mode_unshaded(code: String) -> bool:
	for raw_line in code.split("\n"):
		var line := raw_line.strip_edges()
		if line.begins_with("render_mode") and line.contains("unshaded"):
			return true
	return false


static func _is_plain_only(fname: String, code: String) -> bool:
	if PLAIN_ONLY_SHADERS.has(fname):
		return true
	if code.contains("look_pass.gdshaderinc"):
		return true
	return code.contains("hint_screen_texture") and _has_render_mode_unshaded(code)


static func _estimate_shader_info(path: String, inc_cache: Dictionary) -> Dictionary:
	var fname := path.get_file()
	if SPECIAL_MESH_SHADERS.has(fname) or SHADOW_ONLY_SHADERS.has(fname):
		return {"weight": 0.1, "heavy": false}
	if not FileAccess.file_exists(path):
		return {"weight": 1.0, "heavy": false}
	var text := FileAccess.get_file_as_string(path)
	if text == "":
		return {"weight": 1.0, "heavy": false}
	if (text.contains("shader_type canvas_item") or text.contains("shader_type sky")
			or text.contains("shader_type particles") or text.contains("shader_type fog")) \
			and not text.contains("shader_type spatial"):
		return {"weight": 0.1, "heavy": false}
	var expanded := _expanded_bytes(path, inc_cache, {})
	var node_factor := 1.0 if _is_plain_only(fname, text) else 3.0
	var w := maxf(1.0, (float(expanded) / 4096.0) * node_factor)
	return {"weight": w, "heavy": w >= HEAVY_WEIGHT_THRESHOLD}


static func _expanded_bytes(path: String, inc_cache: Dictionary, visiting: Dictionary) -> int:
	var norm := path.replace("\\", "/")
	if visiting.has(norm):
		return 0
	if inc_cache.has(norm):
		return int(inc_cache[norm])
	if not FileAccess.file_exists(norm):
		inc_cache[norm] = 0
		return 0
	visiting[norm] = true
	var text := FileAccess.get_file_as_string(norm)
	var total := text.length()
	var base_dir := norm.get_base_dir()
	var seen_inc := {}
	for raw_line in text.split("\n"):
		var line := raw_line.strip_edges()
		if not line.begins_with("#include"):
			continue
		var q1 := line.find("\"")
		if q1 < 0:
			continue
		var q2 := line.find("\"", q1 + 1)
		if q2 <= q1 + 1:
			continue
		var inc := line.substr(q1 + 1, q2 - q1 - 1).strip_edges()
		if inc == "":
			continue
		if not inc.begins_with("res://") and not inc.begins_with("user://") and not inc.is_absolute_path():
			inc = base_dir.path_join(inc)
		inc = inc.replace("\\", "/")
		if seen_inc.has(inc):
			continue
		seen_inc[inc] = true
		total += _expanded_bytes(inc, inc_cache, visiting)
	visiting.erase(norm)
	inc_cache[norm] = total
	return total


static func _interleave_heavy(items: Array[_WorkItem]) -> Array[_WorkItem]:
	var heavy: Array[_WorkItem] = []
	var light: Array[_WorkItem] = []
	for item in items:
		if item.is_heavy:
			heavy.append(item)
		else:
			light.append(item)
	if heavy.is_empty() or light.is_empty():
		return items
	var out: Array[_WorkItem] = []
	var lead := mini(4, light.size())
	var li := 0
	while li < lead:
		out.append(light[li])
		li += 1
	out.append(heavy[0])
	var hi := 1
	var rem_light := light.size() - li
	var rem_heavy := heavy.size() - hi
	if rem_heavy <= 0:
		while li < light.size():
			out.append(light[li])
			li += 1
		return out
	var step := float(rem_light) / float(rem_heavy)
	var accum := 0.0
	while li < light.size() or hi < heavy.size():
		if li < light.size():
			out.append(light[li])
			li += 1
			accum += 1.0
		if hi < heavy.size() and (accum >= step or li >= light.size()):
			out.append(heavy[hi])
			hi += 1
			accum -= step
	return out


func _ready() -> void:
	if _staged:
		return
	var t0 := Time.get_ticks_msec()
	if shaders.is_empty():
		for path in collect_paths(mode == "all"):
			var s := load(path) as Shader
			if s != null and s.get_mode() == Shader.MODE_SPATIAL:
				shaders.append(s)
	var box := _box_mesh()
	var materials: Array[Material] = []
	for s in shaders:
		var fname := s.resource_path.get_file()
		if SHADOW_ONLY_SHADERS.has(fname) or SPECIAL_MESH_SHADERS.has(fname):
			continue
		var plain := _is_plain_only(fname, s.code)
		for variant in warm_variants(s):
			var m := ShaderMaterial.new()
			m.shader = variant
			if plain:
				var mi := MeshInstance3D.new()
				mi.mesh = box
				mi.material_override = m
				add_child(mi)
			else:
				_add_material_nodes(self, m, box)
			materials.append(m)
	for m in _standard_materials():
		_add_material_nodes(self, m, box)
		materials.append(m)
	_add_special_meshes(self)
	warmed_msec = Time.get_ticks_msec() - t0
	print("Shader warm-up (%s): %d shaders, %d materials set up in %d ms" % [mode, shaders.size(), materials.size(), warmed_msec])


## The shaders to warm for a loaded shader file: itself, except for the ones with an opaque variant
## (--opaque-early-z, opaque_fade.gd): the variant models, movers and robots are drawn with, and the whole one
## too where something fades (models, far chunks), whose pipelines a cross-fade needs. Movers and robots never
## fade, so only their variant.
static func warm_variants(s: Shader) -> Array[Shader]:
	var out: Array[Shader] = []
	if s == null or not OpaqueFade.enabled() or not OpaqueFade.VARIANT_PATHS.has(s.resource_path):
		out.append(s)
		return out
	var o := OpaqueFade.opaque(s)
	out.append(o)
	if o != s and not s.resource_path.contains("_mover") and not s.resource_path.contains("_robot"):
		out.append(s)
	return out


static func _box_mesh() -> BoxMesh:
	var box := BoxMesh.new()
	box.size = Vector3.ONE * 0.01
	return box


static func silo_beacon_material() -> StandardMaterial3D:
	var beacon := StandardMaterial3D.new()
	beacon.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	beacon.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	beacon.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	beacon.vertex_color_use_as_albedo = true
	beacon.disable_receive_shadows = true
	beacon.disable_fog = true
	return beacon


static func _standard_materials() -> Array[Material]:
	# The standard materials in use: boxes and cones for entities without a model, ghosts, the robots'
	# drop shadows (movers.gd), and RocketVfx SiloBeacons when --pipe-warm-complete is on.
	var shadow := StandardMaterial3D.new()
	shadow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	shadow.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	shadow.cull_mode = BaseMaterial3D.CULL_DISABLED
	var out: Array[Material] = [
		Visuals.solid_material(Color.WHITE),
		Visuals.ghost_material(Color.WHITE),
		shadow,
	]
	if Switches.pipe_warm_complete():
		out.append(silo_beacon_material())
	return out


static func _add_material_nodes(parent_node: Node3D, m: Material, box: BoxMesh) -> void:
	var mi := MeshInstance3D.new()
	mi.mesh = box
	mi.material_override = m
	parent_node.add_child(mi)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = box
	mm.instance_count = 1
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.material_override = m
	parent_node.add_child(mmi)
	# Also warm MULTIMESH_HAS_COLOR (tints, custom-painted/placeholder variants).
	var mm_c := MultiMesh.new()
	mm_c.transform_format = MultiMesh.TRANSFORM_3D
	mm_c.use_colors = true
	mm_c.use_custom_data = true
	mm_c.mesh = box
	mm_c.instance_count = 1
	var mmi_c := MultiMeshInstance3D.new()
	mmi_c.multimesh = mm_c
	mmi_c.material_override = m
	parent_node.add_child(mmi_c)


static func _add_special_meshes(parent_node: Node3D) -> void:
	# The ground: its vertex layout (terrain_mesher.gd TerrainSurface) with the terrain and water materials.
	var ground := MeshInstance3D.new()
	ground.mesh = _ground_mesh()
	if Switches.pipe_warm_complete():
		ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent_node.add_child(ground)
	# Far merged chunks: compressed vertex + color layout, and crown puffs with uncompressed world UV (far_chunks.gd).
	var far := MeshInstance3D.new()
	far.mesh = _far_chunk_mesh()
	parent_node.add_child(far)
	var far_crown := MeshInstance3D.new()
	far_crown.mesh = _far_crown_mesh()
	parent_node.add_child(far_crown)
	if Switches.pipe_warm_complete():
		var dh := MeshInstance3D.new()
		dh.mesh = dh_lod_mesh()
		dh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent_node.add_child(dh)
	if TreeImpostor.enabled():
		var quad := MeshInstance3D.new()
		quad.mesh = _far_impostor_mesh()
		parent_node.add_child(quad)
	if OpaqueFade.enabled():
		# The whole shaders a far chunk's merge fades with (opaque_fade.gd): the same meshes under them.
		for pair: Array in [[far.mesh, FarChunks.material()], [far_crown.mesh, FarChunks.crown_material()]]:
			var whole := OpaqueFade.whole((pair[1] as ShaderMaterial).shader)
			if whole == (pair[1] as ShaderMaterial).shader:
				continue
			var wm := ShaderMaterial.new()
			wm.shader = whole
			var wi := MeshInstance3D.new()
			wi.mesh = pair[0]
			wi.material_override = wm
			parent_node.add_child(wi)


## Distant Horizon compressed solid + water surfaces (lod_mesher.gd), shared by ShaderWarmup and RenderWarm.
static func dh_lod_mesh(formats: Dictionary = {}, keep_shaders: Array[Shader] = []) -> ArrayMesh:
	var solid_a := []
	solid_a.resize(Mesh.ARRAY_MAX)
	solid_a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	solid_a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	solid_a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	solid_a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var water_a := []
	water_a.resize(Mesh.ARRAY_MAX)
	water_a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	water_a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	water_a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	for sp: String in ["res://shaders/lod_solid.gdshader", "res://shaders/lod_solid_masked.gdshader"]:
		var sh := load(sp) as Shader
		if sh != null:
			if not keep_shaders.has(sh):
				keep_shaders.append(sh)
			var mat := ShaderMaterial.new()
			mat.shader = sh
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, solid_a, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
			var idx := mesh.get_surface_count() - 1
			mesh.surface_set_material(idx, mat)
			formats[mesh.surface_get_format(idx)] = true
	for wp: String in ["res://shaders/lod_water.gdshader", "res://shaders/lod_water_masked.gdshader"]:
		var sh := load(wp) as Shader
		if sh != null:
			if not keep_shaders.has(sh):
				keep_shaders.append(sh)
			var mat := ShaderMaterial.new()
			mat.shader = sh
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, water_a, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
			var idx := mesh.get_surface_count() - 1
			mesh.surface_set_material(idx, mat)
			formats[mesh.surface_get_format(idx)] = true
	return mesh


func _request_lookahead() -> void:
	var ahead := max_active_batches * 2
	if _safe_mode and _include_all:
		var has_heavy := false
		for b in _active_batches:
			if b.is_heavy:
				has_heavy = true
				break
		if not has_heavy and _queue_idx < _queue.size() and _queue[_queue_idx].is_heavy:
			has_heavy = true
		ahead = 1 if has_heavy else 2
	elif _safe_mode:
		ahead = max_active_batches
	var target := mini(_queue.size(), _queue_idx + ahead)
	while _preload_idx < target:
		var item: _WorkItem = _queue[_preload_idx]
		_preload_idx += 1
		if item.kind != _ItemKind.SHADER:
			continue
		if _adopt_left(item.path):
			continue
		if not item.path.begins_with("res://") or ResourceLoader.has_cached(item.path):
			continue
		if Workers.load_request(item.path, "Shader") == OK:
			_threaded_paths[item.path] = true


## --warm-ahead: every shader's threaded load asked for at once, add-ons' (user:// or a folder beside the
## exe) too, so their versions compile with the rest (a refused request loads on the main thread later).
func _request_all() -> void:
	for item in _queue:
		if item.kind != _ItemKind.SHADER:
			continue
		if _adopt_left(item.path):
			ahead_adopted += 1
			continue
		if ResourceLoader.has_cached(item.path):
			ahead_cached += 1
			continue
		if Workers.load_request(item.path, "Shader") == OK:
			_threaded_paths[item.path] = true
			ahead_requested += 1
		else:
			ahead_refused += 1
	_preload_idx = _queue.size()


func _process_item(item: _WorkItem) -> Node3D:
	match item.kind:
		_ItemKind.SHADER:
			var s: Shader = null
			if _threaded_paths.has(item.path):
				var status := ResourceLoader.load_threaded_get_status(item.path)
				if status == ResourceLoader.THREAD_LOAD_LOADED or status == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
					s = ResourceLoader.load_threaded_get(item.path) as Shader
				_threaded_paths.erase(item.path)
			if s == null:
				s = load(item.path) as Shader
			if s == null or s.get_mode() != Shader.MODE_SPATIAL:
				return null
			if not shaders.has(s):
				shaders.append(s)
			var fname := item.path.get_file()
			if SPECIAL_MESH_SHADERS.has(fname) or SHADOW_ONLY_SHADERS.has(fname):
				return null
			var batch := Node3D.new()
			add_child(batch)
			var plain := _is_plain_only(fname, s.code)
			for variant in warm_variants(s):
				var m := ShaderMaterial.new()
				m.shader = variant
				if plain:
					var mi := MeshInstance3D.new()
					mi.mesh = _shared_box
					mi.material_override = m
					batch.add_child(mi)
				else:
					_add_material_nodes(batch, m, _shared_box)
			return batch
		_ItemKind.STANDARD:
			var batch := Node3D.new()
			add_child(batch)
			for m in _standard_materials():
				_add_material_nodes(batch, m, _shared_box)
			return batch
		_ItemKind.SPECIAL:
			var batch := Node3D.new()
			add_child(batch)
			_add_special_meshes(batch)
			return batch
	return null


## One quad in the ground's layout (TerrainSurface.FORMAT), shared by ShaderWarmup and RenderWarm.
static func terrain_warm_arrays() -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0.01, 0, 0.01), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	var custom := PackedFloat32Array()
	custom.resize(16)
	a[Mesh.ARRAY_CUSTOM0] = custom
	a[Mesh.ARRAY_CUSTOM1] = custom.duplicate()
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	return a


## One quad in the ground's layout, a surface per material.
static func _ground_mesh() -> ArrayMesh:
	var a := terrain_warm_arrays()
	var mesh := ArrayMesh.new()
	var ground_materials: Array[Material] = [Visuals.terrain_material(), Visuals.water_material()]
	if not Visuals.terrain_opt_old:
		ground_materials.insert(1, Visuals.terrain_shore_material())  # the coast's, its own shader
	for m in ground_materials:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, TerrainMesher.TerrainSurface.FORMAT)
		mesh.surface_set_material(mesh.get_surface_count() - 1, m)
	if Visuals.paving_borders > 0.0:
		a[Mesh.ARRAY_CUSTOM1] = null
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, TerrainMesher.BORDER_FORMAT)
		mesh.surface_set_material(mesh.get_surface_count() - 1, Visuals.paving_border_material())
	return mesh


## One triangle in far_chunks.gd's compressed vertex-color layout.
static func _far_chunk_mesh() -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
	mesh.surface_set_material(0, FarChunks.material())
	return mesh


## One triangle in far_chunks.gd's tree-crown layout (uncompressed float world UV).
static func _far_crown_mesh() -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {}, 0)
	mesh.surface_set_material(0, FarChunks.crown_material())
	return mesh


## One triangle in far_chunks.gd's tree-impostor layout (UV2 and a float CUSTOM0, uncompressed).
static func _far_impostor_mesh() -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(0.01, 0, 0), Vector3(0, 0, 0.01)])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
	var custom := PackedFloat32Array()
	custom.resize(12)
	a[Mesh.ARRAY_CUSTOM0] = custom
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {},
			Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	mesh.surface_set_material(0, FarChunks.impostor_material())
	return mesh


func _process(_delta: float) -> void:
	if not _staged:
		_frames += 1
		if _frames > WARM_FRAMES:
			queue_free()
		return
	if _staged_done:
		return
	var gap_now := Time.get_ticks_msec()
	if _gap_last_msec > 0:
		var gap := gap_now - _gap_last_msec
		worst_frame_ms = maxi(worst_frame_ms, gap)
		if gap > 250:
			frames_over_250 += 1
	_gap_last_msec = gap_now
	if _ahead:
		_process_ahead()
		return
	var now_msec := Time.get_ticks_msec()
	var frame_gap_ms := (now_msec - _last_process_msec) if _last_process_msec > 0 else 0
	_last_process_msec = now_msec

	var still_active: Array[_ActiveBatch] = []
	var has_active_heavy := false
	for b in _active_batches:
		b.frames += 1
		if b.frames >= b.hold_frames:
			if is_instance_valid(b.node):
				if b.node.get_parent() == self:
					remove_child(b.node)
				b.node.queue_free()
			done_count += 1
			completed_weight += b.weight
		else:
			still_active.append(b)
			if b.is_heavy:
				has_active_heavy = true
	_active_batches = still_active
	if not _active_batches.is_empty():
		current_label = _active_batches[_active_batches.size() - 1].label

	var safe_cold := _safe_mode and _include_all
	if safe_cold and _budget_ms > 0:
		if _had_work_last_frame:
			if frame_gap_ms >= SAFE_STALL_LONG_MS:
				_cooldown_frames = maxi(_cooldown_frames, 2)
			elif frame_gap_ms >= SAFE_STALL_SHORT_MS:
				_cooldown_frames = maxi(_cooldown_frames, 1)
		if _cooldown_frames > 0 and _breather_streak < MAX_CONSECUTIVE_BREATHERS:
			_cooldown_frames -= 1
			_breather_streak += 1
			_had_work_last_frame = not _active_batches.is_empty()
			_check_staged_complete()
			return
		_breather_streak = 0

	_request_lookahead()
	var frame_start := Time.get_ticks_msec()
	var processed := 0
	var skipped := 0
	var limit := 1 if _budget_ms <= 0 else (1 if safe_cold else max_active_batches)
	while _queue_idx < _queue.size() and _active_batches.size() < max_active_batches:
		if _budget_ms <= 0:
			if processed >= 1 or skipped >= 1:
				break
		else:
			if processed >= limit:
				break
			if safe_cold:
				if skipped >= 4:
					break
				if has_active_heavy:
					break
				if _queue[_queue_idx].is_heavy and not _active_batches.is_empty():
					break
			if (processed > 0 or skipped > 0) and int(Time.get_ticks_msec() - frame_start) >= _budget_ms:
				break
		var item: _WorkItem = _queue[_queue_idx]
		_queue_idx += 1
		current_label = item.label
		var batch := _process_item(item)
		if batch != null:
			var hold := SAFE_HEAVY_HOLD_FRAMES if (safe_cold and item.is_heavy) else STAGED_WARM_FRAMES
			_active_batches.append(_ActiveBatch.new(batch, item.label, item.weight, item.is_heavy, hold))
			processed += 1
			if item.is_heavy:
				has_active_heavy = true
			if safe_cold and background_throttle:
				_cooldown_frames = maxi(_cooldown_frames, 1)
		else:
			done_count += 1
			completed_weight += item.weight
			skipped += 1

	_had_work_last_frame = not _active_batches.is_empty()
	_check_staged_complete()


## --warm-ahead's frame: free the shown items whose frames are up, then make arrived shaders' items
## hidden ("arrive") or, once all have arrived, show the hidden ones a few a frame ("show").
func _process_ahead() -> void:
	var now_msec := Time.get_ticks_msec()
	var frame_gap_ms := (now_msec - _last_process_msec) if _last_process_msec > 0 else 0
	_last_process_msec = now_msec
	var share_rest := 1.0 - AHEAD_ARRIVE_SHARE
	var still_active: Array[_ActiveBatch] = []
	var has_active_heavy := false
	for b in _active_batches:
		b.frames += 1
		if b.frames >= b.hold_frames:
			if is_instance_valid(b.node):
				if b.node.get_parent() == self:
					remove_child(b.node)
				b.node.queue_free()
			done_count += 1
			completed_weight += b.weight * share_rest
		else:
			still_active.append(b)
			if b.is_heavy:
				has_active_heavy = true
	_active_batches = still_active
	var frame_start := Time.get_ticks_msec()
	if warm_phase == "arrive":
		var per_frame := 1 if background_throttle else AHEAD_PER_FRAME
		var made := 0
		var skipped := 0
		var i := 0
		while i < _pending.size() and made < per_frame and skipped < AHEAD_SKIPS_PER_FRAME:
			if made > 0 and int(Time.get_ticks_msec() - frame_start) >= _budget_ms:
				break
			var item: _WorkItem = _pending[i]
			if item.kind == _ItemKind.SHADER and _threaded_paths.has(item.path) \
					and ResourceLoader.load_threaded_get_status(item.path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				i += 1
				continue
			# "Standard materials" and "Terrain & far chunks" load terrain/water/far shaders on this thread:
			# made only once every shader has arrived, so none waits on a threaded load still in flight.
			if item.kind != _ItemKind.SHADER and _pending_shaders > 0:
				i += 1
				continue
			_pending.remove_at(i)
			if item.kind == _ItemKind.SHADER:
				_pending_shaders -= 1
			current_label = item.label
			arrived_count += 1
			completed_weight += item.weight * AHEAD_ARRIVE_SHARE
			var batch := _process_item(item)
			if batch != null:
				batch.visible = false
				_hidden.append(_ActiveBatch.new(batch, item.label, item.weight, item.is_heavy, STAGED_WARM_FRAMES))
				made += 1
			else:
				done_count += 1
				completed_weight += item.weight * share_rest
				skipped += 1
		if _pending.is_empty():
			warm_phase = "show"
			_queue_idx = _queue.size()
			_last_process_msec = Time.get_ticks_msec()
			_cooldown_frames = 0
			_breather_streak = 0
			_had_work_last_frame = false
			print("Shader warm-up (ahead): %d items arrived, hidden, at %d ms (%d pipelines)" % [
				_hidden.size(), Time.get_ticks_msec() - _staged_t0, pipelines_compiled()])
	elif warm_phase == "show":
		if _safe_mode and _budget_ms > 0:
			if _had_work_last_frame:
				if frame_gap_ms >= SAFE_STALL_LONG_MS:
					_cooldown_frames = maxi(_cooldown_frames, 2)
				elif frame_gap_ms >= SAFE_STALL_SHORT_MS:
					_cooldown_frames = maxi(_cooldown_frames, 1)
			if _cooldown_frames > 0 and _breather_streak < MAX_CONSECUTIVE_BREATHERS:
				_cooldown_frames -= 1
				_breather_streak += 1
				_had_work_last_frame = not _active_batches.is_empty()
				if _hidden.is_empty():
					_check_staged_complete()
				return
			_breather_streak = 0
		var per_frame := 1 if background_throttle else AHEAD_REVEAL_PER_FRAME
		var n := 0
		var revealed_heavy := false
		while not _hidden.is_empty() and n < per_frame:
			if n > 0 and int(Time.get_ticks_msec() - frame_start) >= _budget_ms:
				break
			var next_b: _ActiveBatch = _hidden[0]
			if next_b.is_heavy and (has_active_heavy or revealed_heavy):
				break
			var b: _ActiveBatch = _hidden.pop_front()
			if is_instance_valid(b.node):
				b.node.visible = true
			current_label = b.label
			_active_batches.append(b)
			shown_count += 1
			n += 1
			if b.is_heavy:
				revealed_heavy = true
				has_active_heavy = true
				break
		_had_work_last_frame = n > 0 or not _active_batches.is_empty()
	if warm_phase == "show" and _hidden.is_empty():
		_check_staged_complete()


func _check_staged_complete() -> void:
	if _queue_idx >= _queue.size() and _active_batches.is_empty() and _hidden.is_empty() and _pending.is_empty():
		done_count = total_count
		completed_weight = total_weight
		_staged_done = true
		warmed_msec = int(Time.get_ticks_msec() - _staged_t0)
		print("Shader warm-up (staged, %s%s): %d shaders, %d items set up in %d ms (%d pipelines; worst frame %d ms, %d over 250 ms)" % [
			"all" if _include_all else "loaded", ", ahead" if _ahead else "", shaders.size(), total_count, warmed_msec,
			pipelines_compiled(), worst_frame_ms, frames_over_250])
		set_process(false)
