extends RefCounted
## Pipelines compiled before anything draws them (client-cpu.md 12). The 0.2-0.9 s frames while
## joining were Godot compiling a new model's pipelines inside its draw: 6 frames of 174-781 ms in
## a join's first 17 s, two a laps run.
##
## Godot 4.7.2 (renderer_rd/forward_clustered) builds a new instance's surface cache for every
## instance in the scene, seen or not, and queues the pipelines it can need (colour, depth, shadow,
## normal-roughness...) on its worker threads from there; a draw stalls only when its pipeline isn't
## compiled yet. Pipelines belong to the shader and the mesh's vertex format, not to the mesh or
## the material instance. So a mesh whose surfaces bring a (shader, vertex format) not seen yet gets
## a one-instance MultiMesh far below the world, out of every view and shadow split, and chunks
## leave the model out until it has been there HOLD_MSEC and WARM_FRAMES frames (ready()), as they
## do while it is being read: drawn a moment later, never a frozen frame. The model's levels of
## detail and shadow stand-in are warmed the same way once made (not waited for).
##
## Each save's models are kept by name (user://seen-models/<save id>.json) and asked for at the
## welcome, so they are read while the join's loading screen is up (world.gd join_left, front_end.gd).
## `--pipeline-warm=off` draws models as soon as they are made, as before; `--pipeline-warm=<msec>`
## sets HOLD_MSEC. Off headless (nothing is drawn: tests build chunks and look at them at once) unless
## `--pipeline-warm=on`.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const Switches := preload("res://scripts/switches.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const OpaqueFade := preload("res://scripts/world/opaque_fade.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")

const HOLD_MSEC := 1000
## Bounded ceiling so headless or stalled renderers never hold chunks/loading screens indefinitely.
const MAX_HOLD_MSEC := 3000
## Quiet window after any pipeline compilation monitor bump before releasing cold entries.
const PIPE_SETTLE_MSEC := 180
const WARM_FRAMES := 3
## Where the warming instances stand: far under the world, so no camera or shadow split meets them.
const FAR := Vector3(0.0, -20000.0, 0.0)
const SAVE_DIR := "user://seen-models"
const SAVE_EVERY_MSEC := 60000

static var enabled := true
static var hold_msec := HOLD_MSEC
static var _args_read := false
## --pipeline-warm-async-flush=off: write user://seen-models/<save>.json synchronously on the main thread.
static var async_flush := Switches.on("--pipeline-warm-async-flush")
static var _flush_job := -1
static var _flush_holder: Array = []

static var _root: Node3D
static var _known := {}  # key -> true: its pipelines compiled (been in the scene long enough)
static var _pending := {}  # key -> [MultiMeshInstance3D, process frame, msec, rt_seq] while they compile
static var _blocking_pending := {}  # key -> true for near-spawn blocking warmups (model_ready / mesh_ready)
static var _users := {}  # GeometryInstance3D -> how many keys still wait on it
static var _ready := {}  # Mesh -> true: every surface (and moving part + ready extras) of the mesh is warm
static var _ready_variants := {}  # "id:cs:uc:mi" -> true: non-default mesh_ready variant is warm
static var _models := {}  # of those, the models chunks draw (their levels and stand-ins warmed too)
static var _extras := {}  # model Mesh -> [levels warmed, stand-in warmed]
static var _extras_wait := {}  # model Mesh -> true while waiting on ModelLods levels or proxy warmup
static var _whole_done := {}  # Mesh (or variant key) -> true: its fade variants (opaque_fade.gd) asked to be warmed
static var _whole_mats := {}  # a whole Shader -> the material the warming instance wears
static var _extras_gen := -1
static var _extras_proxy_gen := -1
static var _extras_dirty := false
## Async render-thread fence so entries aren't released while RT / driver PSO compilation is still running.
static var _rt_mu := Mutex.new()
static var _rt_seq_sent := 0
static var _rt_seq_done := 0
static var _rt_in_flight := false
static var _last_pipe_total := -1
static var _last_pipe_change_msec := 0
## Goes up whenever pipelines became ready (world.gd draws the chunks that left models out again).
static var generation := 0
## For probes and tests: warming instances made, models left out, extras queued, ceiling releases.
static var instances_made := 0
static var models_held := 0
static var extras_waited := 0
static var ceiling_releases := 0

## This save's models: the save id, model name -> true, whether the list changed since written.
static var _save_id := ""
static var _seen := {}
static var _seen_mesh := {}  # Mesh -> true: ready and its names noted on this save
static var _seen_dirty := false
static var _saved_msec := 0
## How many names the save's list asked for at the welcome, and those not asked for yet: fed to
## ModelLibrary while it has few jobs waiting (poll), so the models the first chunks ask for don't
## queue behind a whole base's list.
static var listed := 0
static var _preload: Array[String] = []
static var _preload_warm: Array[String] = []
static var _preload_blocking := {}
static var _preload_warm_i := 0


static func _read_args() -> void:
	_args_read = true
	enabled = DisplayServer.get_name() != "headless"
	for arg in Switches.args():
		if arg.begins_with("--pipeline-warm="):
			var v := arg.get_slice("=", 1)
			if v == "off":
				enabled = false
			elif v == "on":
				enabled = true
			elif v.is_valid_int():
				enabled = true
				hold_msec = maxi(0, int(v))


## The node the warming instances go under (world.gd, in the world's scene).
static func attach(parent: Node3D) -> void:
	if not _args_read:
		_read_args()
	if _root != null and is_instance_valid(_root):
		_root.queue_free()
	_root = Node3D.new()
	_root.name = "PipelineWarm"
	parent.add_child(_root)
	# What was warming under the last world went with it: compiling had started, so it counts.
	for key in _pending:
		_known[key] = true
	_pending.clear()
	_blocking_pending.clear()
	_users.clear()
	_extras_gen = -1
	_extras_proxy_gen = -1
	_extras_dirty = not _extras_wait.is_empty()
	_last_pipe_total = _pipeline_monitor_total()
	_last_pipe_change_msec = 0


static func _track_model(mesh: Mesh) -> void:
	if mesh == null:
		return
	if not _models.has(mesh):
		_models[mesh] = true
		_extras_wait[mesh] = true
		_extras_dirty = true


## Whether a chunk may draw this entity's model now: its own surfaces, moving parts, and any
## ready ModelLods levels/shadow stand-ins have finished compiling. Starts warming them if not.
static func model_ready(mesh: Mesh, proto_name: String, proto_type: String, extra: Dictionary, dir: int) -> bool:
	if mesh == null or _seen_mesh.has(mesh):
		return true
	if not _args_read:
		_read_args()
	_note(proto_name)
	var variant := ModelLibrary.model_name(proto_name, proto_type, extra, dir)
	if variant != proto_name:
		_note(variant)
	if not enabled:
		_seen_mesh[mesh] = true
		return true
	if not _ready.has(mesh):
		var parts := ModelLibrary.parts_for_entity(proto_name, proto_type, extra, dir)
		var warm := _mesh_ready(mesh, null, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, true, false, false)
		_track_model(mesh)
		if not ModelLods.full_detail and _root != null and is_instance_valid(_root):
			ModelLods.proxy_for(mesh)
		for part in parts:
			if part.mesh != null:
				if not _mesh_ready(part.mesh, null, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, true, false, false):
					warm = false
				_track_model(part.mesh)
				if ModelLods.part_has_levels(part) and _root != null and is_instance_valid(_root):
					ModelLods.proxy_for(part.mesh)
		if not _warm_extras_for(mesh):
			warm = false
		for part in parts:
			if part.mesh != null and not _warm_extras_for(part.mesh):
				warm = false
		if not warm:
			models_held += 1
			return false
		_ready[mesh] = true
	elif not _warm_extras_for(mesh):
		models_held += 1
		return false
	_seen_mesh[mesh] = true
	return true


## model_ready() for a mesh without moving parts or a name to note (remnants, sprite cards).
static func mesh_ready(mesh: Mesh, use_colors := false, as_mesh_instance := false,
		cast_shadow: GeometryInstance3D.ShadowCastingSetting = GeometryInstance3D.SHADOW_CASTING_SETTING_ON) -> bool:
	if mesh == null:
		return true
	var complete := Switches.pipe_warm_complete()
	var default_mode := (not complete) or (not use_colors and not as_mesh_instance
		and cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
	var vkey := ""
	if default_mode:
		if _ready.has(mesh):
			return true
	else:
		vkey = "%d:%d:%d:%d" % [mesh.get_instance_id(), int(cast_shadow), 1 if use_colors else 0, 1 if as_mesh_instance else 0]
		if _ready_variants.has(vkey):
			return true
	if not _args_read:
		_read_args()
	var uc := use_colors if complete else false
	var as_mi := as_mesh_instance if complete else false
	var cs := cast_shadow if complete else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if not enabled or _mesh_ready(mesh, null, cs, true, uc, as_mi):
		if default_mode:
			_ready[mesh] = true
		else:
			_ready_variants[vkey] = true
		return true
	models_held += 1
	return false


## Whether a mesh's surfaces (drawn with `override`, or their own materials) are warm; starts the ones
## that aren't.
static func _mesh_ready(mesh: Mesh, override: Material,
		cast_shadow: GeometryInstance3D.ShadowCastingSetting = GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
		blocking := false, use_colors := false, as_mesh_instance := false) -> bool:
	if _root == null or not is_instance_valid(_root):
		return true  # no world to warm in (tests): nothing waits
	var complete := Switches.pipe_warm_complete()
	var uc := use_colors if complete else false
	var as_mi := as_mesh_instance if complete else false
	var whole_key: Variant = ("%d:%d:%d" % [mesh.get_instance_id(), 1 if uc else 0, 1 if as_mi else 0]) if complete else mesh
	if not _whole_done.has(whole_key):
		_whole_done[whole_key] = true
		_warm_whole(mesh, uc, as_mi)
	var missing: Array[String] = []
	for i in mesh.get_surface_count():
		var key := _key(mesh, i, override, cast_shadow, uc, as_mi)
		if not _known.has(key) and not missing.has(key):
			missing.append(key)
	if missing.is_empty():
		return true
	var gi: GeometryInstance3D = null
	for key in missing:
		if blocking:
			_blocking_pending[key] = true
		if _pending.has(key):
			continue
		if gi == null:
			gi = _instance(mesh, override, cast_shadow, uc, as_mi)
		_pending[key] = [gi, Engine.get_process_frames(), Time.get_ticks_msec(), -1]
		_users[gi] = int(_users.get(gi, 0)) + 1
	return false


## The whole shaders (with the cross-fade's discard) of a mesh's opaque-variant surfaces, warmed too (--opaque-early-z):
## a model's materials wear them while it fades (opaque_fade.gd), so their pipelines are made before the first fade
## rather than inside it. Nothing waits for these (the draw they serve is a 0.3 s cross-fade).
static func _warm_whole(mesh: Mesh, use_colors := false, as_mesh_instance := false) -> void:
	if not OpaqueFade.enabled():
		return
	var complete := Switches.pipe_warm_complete()
	var mode_tag := ("mi:" if as_mesh_instance else ("mmc:" if use_colors else "mm:")) if complete else ""
	var by_shader := {}  # whole Shader -> [its surfaces' keys not warm yet]
	for i in mesh.get_surface_count():
		var m := mesh.surface_get_material(i) as ShaderMaterial
		if m == null or m.shader == null or not OpaqueFade.has_define(m.shader):
			continue
		var whole := OpaqueFade.whole(m.shader)
		var key := "w%s%d:%s" % [mode_tag, whole.get_instance_id(), ("f%d" % (mesh as ArrayMesh).surface_get_format(i)) if mesh is ArrayMesh else ("m%d" % mesh.get_instance_id())]
		if _known.has(key) or _pending.has(key):
			continue
		if not by_shader.has(whole):
			by_shader[whole] = []
		(by_shader[whole] as Array).append(key)
	for whole: Shader in by_shader:
		var mat: ShaderMaterial = _whole_mats.get(whole)
		if mat == null:
			mat = ShaderMaterial.new()
			mat.shader = whole
			_whole_mats[whole] = mat
		var gi := _instance(mesh, mat, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, use_colors, as_mesh_instance)
		for key: String in by_shader[whole]:
			_pending[key] = [gi, Engine.get_process_frames(), Time.get_ticks_msec(), -1]
			_users[gi] = int(_users.get(gi, 0)) + 1


static func _shadow_tag(cast_shadow: GeometryInstance3D.ShadowCastingSetting) -> String:
	if cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		return "sh0"
	if cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
		return "shO"
	if cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED:
		return "sh2"
	return "sh1"


## What a surface's pipelines depend on: its shader (a ShaderMaterial's; another material counts as
## its own) and next passes, its vertex format, cast_shadow mode, and draw mode (mi / mm / mmc).
static func _key(mesh: Mesh, i: int, override: Material,
		cast_shadow: GeometryInstance3D.ShadowCastingSetting = GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
		use_colors := false, as_mesh_instance := false) -> String:
	var m: Material = override if override != null else mesh.surface_get_material(i)
	var key := ""
	if Switches.pipe_warm_complete():
		var mode_tag := "mi" if as_mesh_instance else ("mmc" if use_colors else "mm")
		key = "%s:%s:" % [_shadow_tag(cast_shadow), mode_tag]
	else:
		key = "s:" if cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY else ""
	var depth := 0
	while m != null and depth < 4:
		var who: Object = m
		if m is ShaderMaterial and (m as ShaderMaterial).shader != null:
			who = (m as ShaderMaterial).shader
		key += "%d:" % who.get_instance_id()
		m = m.next_pass
		depth += 1
	if mesh is ArrayMesh:
		key += "f%d" % (mesh as ArrayMesh).surface_get_format(i)
	else:
		key += "m%d" % mesh.get_instance_id()
	return key


static func _instance(mesh: Mesh, override: Material,
		cast_shadow: GeometryInstance3D.ShadowCastingSetting = GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
		use_colors := false, as_mesh_instance := false) -> GeometryInstance3D:
	if as_mesh_instance and Switches.pipe_warm_complete():
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.position = FAR
		mi.cast_shadow = cast_shadow
		if override != null:
			mi.material_override = override
		_root.add_child(mi)
		instances_made += 1
		return mi
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = use_colors and Switches.pipe_warm_complete()
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = 1
	mm.set_instance_transform(0, Transform3D(Basis.IDENTITY, FAR))
	if mm.use_colors:
		mm.set_instance_color(0, Color.WHITE)
	mm.set_instance_custom_data(0, Color(0.0, 0.0, 0.0, 0.0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = cast_shadow
	if override != null:
		mmi.material_override = override
	_root.add_child(mmi)
	instances_made += 1
	return mmi


static func _on_rt_fence(seq: int) -> void:
	_rt_mu.lock()
	if seq > _rt_seq_done:
		_rt_seq_done = seq
	_rt_in_flight = false
	_rt_mu.unlock()


static func _rt_done_seq() -> int:
	_rt_mu.lock()
	var done := _rt_seq_done
	_rt_mu.unlock()
	return done


static func _request_rt_fence() -> int:
	_rt_mu.lock()
	if not _rt_in_flight:
		_rt_seq_sent += 1
		_rt_in_flight = true
		var seq := _rt_seq_sent
		_rt_mu.unlock()
		RenderingServer.call_on_render_thread(_on_rt_fence.bind(seq))
		return seq
	var seq := _rt_seq_sent
	_rt_mu.unlock()
	return seq


static func _pipeline_monitor_total() -> int:
	return (int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_CANVAS))
		+ int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_MESH))
		+ int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SURFACE))
		+ int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW))
		+ int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SPECIALIZATION)))


static func _sample_pipelines(now: int) -> void:
	var total := _pipeline_monitor_total()
	if _last_pipe_total >= 0 and total > _last_pipe_total:
		_last_pipe_change_msec = now
	_last_pipe_total = total


static func _safety_ceiling() -> int:
	if hold_msec < HOLD_MSEC:
		return clampi(maxi(hold_msec * 3, hold_msec + 150), hold_msec, MAX_HOLD_MSEC)
	return maxi(hold_msec, MAX_HOLD_MSEC)


## Once a frame (world.gd): drains newly ready ModelLods extras immediately, then releases pending
## pipelines only after WARM_FRAMES, hold_msec, render-thread fence and compile quiet (bounded by
## _safety_ceiling so headless or stalled renderers never hang). True when some became ready.
static func poll() -> bool:
	_poll_flush()
	if enabled and (_extras_dirty or ModelLods.level_generation != _extras_gen or ModelLods.generation != _extras_proxy_gen):
		_extras_gen = ModelLods.level_generation
		_extras_proxy_gen = ModelLods.generation
		_extras_dirty = false
		var t_px := Time.get_ticks_usec()
		_warm_extras()
		Probing.add("pw_extras", t_px)
	var changed := false
	if not _pending.is_empty():
		var frame := Engine.get_process_frames()
		var now := Time.get_ticks_msec()
		_sample_pipelines(now)
		var ceiling := _safety_ceiling()
		var pipes_settling := _last_pipe_change_msec > 0 and now - _last_pipe_change_msec < PIPE_SETTLE_MSEC
		var rt_done := _rt_done_seq()
		for key: String in _pending.keys():
			var entry: Array = _pending[key]
			var elapsed := now - int(entry[2])
			var hit_ceiling := elapsed >= ceiling
			if not hit_ceiling:
				if frame - int(entry[1]) < WARM_FRAMES or elapsed < hold_msec:
					continue
				if int(entry[3]) < 0:
					entry[3] = _request_rt_fence()
					rt_done = _rt_done_seq()
				if rt_done < int(entry[3]) or pipes_settling:
					continue
			else:
				ceiling_releases += 1
			_pending.erase(key)
			_blocking_pending.erase(key)
			_known[key] = true
			changed = true
			var gi: GeometryInstance3D = entry[0] as GeometryInstance3D
			var left := int(_users.get(gi, 1)) - 1
			if left > 0:
				_users[gi] = left
			else:
				_users.erase(gi)
				if gi != null and is_instance_valid(gi):
					if Switches.pipe_warm_complete() and gi.is_inside_tree():
						FreeLater.node(gi)
					else:
						gi.queue_free()
	var asked := 0
	while not _preload.is_empty() and asked < 32 and ModelLibrary.pending_count() < ModelLibrary.load_jobs + 2:
		var pre_name: String = _preload.pop_back()
		ModelLibrary.ready(pre_name)  # read on a worker from now (a name without a model: nothing)
		_preload_warm.append(pre_name)
		asked += 1
	if enabled and _root != null and is_instance_valid(_root) and not _preload_warm.is_empty():
		var t_pp := Time.get_ticks_usec()
		_warm_preloaded()
		Probing.add("pw_preloaded", t_pp)
	if Time.get_ticks_msec() - _saved_msec > SAVE_EVERY_MSEC:
		if async_flush:
			flush_async()
		else:
			flush()
	if changed:
		generation += 1
		if not _extras_wait.is_empty():
			_extras_dirty = true
	return changed


## Queues ready ModelLods levels and shadow stand-in for `mesh`. Returns true once all currently
## available extras have finished warming (no pending entry still compiling).
static func _warm_extras_for(mesh: Mesh) -> bool:
	if not enabled or mesh == null or _root == null or not is_instance_valid(_root):
		return true
	var done: Array = _extras.get(mesh, [0, false])
	var all_warm := true
	var levels := ModelLods.levels(mesh)
	if levels.size() > int(done[0]) or int(done[0]) > 0:
		for level: Array in levels:
			var lm: Mesh = level[0] as Mesh
			if lm != null and not _mesh_ready(lm, null):
				all_warm = false
		if all_warm and not levels.is_empty():
			done[0] = levels.size()
	var proxy_submitted := bool(done[1])
	if not proxy_submitted and not ModelLods.full_detail:
		var proxy := ModelLods.proxy_for(mesh)
		if proxy == null:
			done[1] = true
		elif ModelLods.is_ready(proxy):
			if proxy.get_surface_count() > 0:
				if not _mesh_ready(proxy, null, GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY):
					all_warm = false
				else:
					done[1] = true
			else:
				done[1] = true
	_extras[mesh] = done
	if not all_warm:
		extras_waited += 1
	return all_warm


## The tracked models' levels of detail and shadow stand-ins, warmed as soon as ModelLods finishes
## them (listening to both level_generation and proxy generation).
static func _warm_extras() -> void:
	var targets: Array = _extras_wait.keys() if not _extras_wait.is_empty() else _models.keys()
	for mesh: Mesh in targets:
		var warm := _warm_extras_for(mesh)
		var done: Array = _extras.get(mesh, [0, false])
		var levels_done := not ModelLods.levels(mesh).is_empty() or ModelLods.full_detail
		if warm and bool(done[1]) and levels_done:
			_extras_wait.erase(mesh)


## Warms pipelines of save-preloaded models once their workers finish, before the player reaches them.
static func _warm_preloaded() -> void:
	var checked := 0
	var limit := mini(_preload_warm.size(), 8)
	while checked < limit and not _preload_warm.is_empty():
		_preload_warm_i = _preload_warm_i % _preload_warm.size()
		var n := _preload_warm[_preload_warm_i]
		checked += 1
		if ModelLibrary.ready(n):
			_preload_warm.remove_at(_preload_warm_i)
			var is_blocking := bool(_preload_blocking.erase(n))
			var mesh := ModelLibrary.mesh_for(n)
			if mesh != null:
				_mesh_ready(mesh, null, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, is_blocking)
				_track_model(mesh)
				if not ModelLods.full_detail:
					ModelLods.proxy_for(mesh)
				_warm_extras_for(mesh)
				for part in ModelLibrary.parts_for(n):
					if part.mesh != null:
						_mesh_ready(part.mesh, null, GeometryInstance3D.SHADOW_CASTING_SETTING_ON, is_blocking)
						_track_model(part.mesh)
						if ModelLods.part_has_levels(part):
							ModelLods.proxy_for(part.mesh)
						_warm_extras_for(part.mesh)
		else:
			_preload_warm_i += 1


## True when any preloaded models are still waiting to be queued or warmed (world.gd pre-ready poll).
static func has_preloads() -> bool:
	return not _preload.is_empty() or not _preload_warm.is_empty()


## Priority-queues models (e.g. character and armour looks at welcome) ahead of the save's list so
## they parse on workers and compile pipelines while the join loading screen is up.
static func preload_models(names: Array[String], blocking := false) -> void:
	if not _args_read:
		_read_args()
	if not enabled:
		return
	for n: String in names:
		if n == "":
			continue
		if blocking:
			_preload_blocking[n] = true
		if not _preload_warm.has(n):
			ModelLibrary.ready(n)
			_preload_warm.push_front(n)
		var idx := _preload.find(n)
		if idx >= 0:
			_preload.remove_at(idx)


## Pipelines still being given their time.
static func pending_count() -> int:
	return _pending.size()


## Blocking near-spawn pipelines (requested via model_ready() / mesh_ready()) still compiling.
static func blocking_pending_count() -> int:
	return _blocking_pending.size()


## Snapshot for diagnostics/probes when `pipelines > 0` hits (zero allocation when idle).
static func debug_state() -> Dictionary:
	_rt_mu.lock()
	var sent := _rt_seq_sent
	var done := _rt_seq_done
	var in_flight := _rt_in_flight
	_rt_mu.unlock()
	return {
		"pending": _pending.size(),
		"models_held": models_held,
		"instances_made": instances_made,
		"extras_waiting": _extras_wait.size(),
		"extras_waited": extras_waited,
		"rt_sent": sent,
		"rt_done": done,
		"rt_in_flight": in_flight,
		"ceiling_releases": ceiling_releases,
		"hold_msec": hold_msec,
	}


# --- each save's models -------------------------------------------------------------------------

static func _note(name: String) -> void:
	if _save_id != "" and not _seen.has(name):
		_seen[name] = true
		_seen_dirty = true


static func _path(save_id: String) -> String:
	return SAVE_DIR.path_join(save_id.validate_filename() + ".json")


## The welcome: this save's models from its list, read on workers from now on (poll) while the
## join's loading screen is up.
static func on_welcome(save_id: String) -> void:
	wait_flush()
	if not _args_read:
		_read_args()
	if save_id == _save_id:
		return
	flush()
	_save_id = save_id
	_seen = {}
	_seen_mesh = {}
	_seen_dirty = false
	listed = 0
	_preload.clear()
	_preload_warm.clear()
	_preload_blocking.clear()
	_preload_warm_i = 0
	if save_id == "" or not FileAccess.file_exists(_path(save_id)):
		return
	var names = JSON.parse_string(FileAccess.get_file_as_string(_path(save_id)))
	if not (names is Array):
		return
	for n in names:
		if n is String:
			_seen[n] = true
			_preload.append(n)
			listed += 1
	_preload.reverse()  # (taken from the back: in the list's order)


static func _poll_flush() -> void:
	if _flush_job < 0:
		return
	if not JobPool.task_done(_flush_job, "io"):
		return
	JobPool.task_finish(_flush_job, "io")
	_flush_job = -1
	_flush_holder.clear()


static func wait_flush() -> void:
	if _flush_job < 0:
		return
	JobPool.task_finish(_flush_job, "io")
	_flush_job = -1
	_flush_holder.clear()


static func _write_seen_file(abs_dir: String, abs_path: String, names: Array) -> void:
	DirAccess.make_dir_recursive_absolute(abs_dir)
	names.sort()
	var tmp := "%s.tmp.%d" % [abs_path, OS.get_process_id()]
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(names))
	file.close()
	var err := DirAccess.rename_absolute(tmp, abs_path)
	if err != OK:
		DirAccess.remove_absolute(tmp)


static func flush_async() -> void:
	_poll_flush()
	if _flush_job >= 0:
		return
	_saved_msec = Time.get_ticks_msec()
	if not _seen_dirty or _save_id == "":
		return
	_seen_dirty = false
	var names: Array = _seen.keys()
	var abs_dir := ProjectSettings.globalize_path(SAVE_DIR)
	var abs_path := ProjectSettings.globalize_path(_path(_save_id))
	var holder := [names]
	_flush_holder = holder
	var work := func() -> void:
		_write_seen_file(abs_dir, abs_path, names)
	_flush_job = JobPool.task(work, JobPool.FAR, "seen models flush", holder, "io")


## Writes this save's list if it changed (also every SAVE_EVERY_MSEC, and when the world goes).
static func flush() -> void:
	wait_flush()
	_saved_msec = Time.get_ticks_msec()
	if not _seen_dirty or _save_id == "":
		return
	_seen_dirty = false
	_write_seen_file(ProjectSettings.globalize_path(SAVE_DIR), ProjectSettings.globalize_path(_path(_save_id)), _seen.keys())
