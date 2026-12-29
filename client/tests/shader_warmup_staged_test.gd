extends SceneTree
## Tests for time-sliced ShaderWarmup and RenderWarm staged APIs plus legacy start() compatibility.
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/shader_warmup_staged_test.gd
## Prints "SHADER WARMUP STAGED FAILS: 0" when all pass; quits with 1 otherwise.

const ShaderWarmup := preload("res://scripts/world/shader_warmup.gd")
const RenderWarm := preload("res://scripts/world/render_warm.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const Switches := preload("res://scripts/switches.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("shader_warmup_staged_test")
	var fail_fast := func() -> void:
		print("FAIL: test timed out")
		TestEnv.clean()
		quit(1)
	create_timer(30.0).timeout.connect(fail_fast)
	_run.call_deferred()


func _run() -> void:
	var holder := Node3D.new()
	holder.name = "Holder"
	root.add_child(holder)

	var shaders_was: Array[Shader] = ShaderWarmup.shaders.duplicate()
	var mode_was := ShaderWarmup.mode
	var compile_mode_was := ShaderWarmup.compile_mode
	var ahead_was := ShaderWarmup.warm_ahead
	var msec_was := ShaderWarmup.warmed_msec
	var boot_was := ShaderWarmup.handled_by_boot
	var render_done_was := RenderWarm.done

	_test_collect_paths()
	_test_weights_and_interleave()
	await _test_shader_warmup_staged(holder)
	await _test_warm_ahead(holder)
	await _test_warm_ahead_stop(holder)
	await _test_warm_ahead_throttle(holder)
	_test_process_ahead_heavy_pacing(holder)
	await _test_shader_warmup_legacy(holder)
	await _test_render_warm(holder)

	ShaderWarmup.shaders = shaders_was
	ShaderWarmup.mode = mode_was
	ShaderWarmup.compile_mode = compile_mode_was
	ShaderWarmup.warm_ahead = ahead_was
	ShaderWarmup.warmed_msec = msec_was
	ShaderWarmup.handled_by_boot = boot_was
	RenderWarm.done = render_done_was
	holder.queue_free()
	await process_frame

	print("SHADER WARMUP STAGED FAILS: %d" % _fails)
	TestEnv.clean()
	quit(1 if _fails > 0 else 0)


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _test_collect_paths() -> void:
	var all_paths := ShaderWarmup.collect_paths(true)
	_check(all_paths.has("res://shaders/terrain.gdshader") and all_paths.has("res://shaders/factorio_material.gdshader")
		and all_paths.has("res://shaders/far_merged.gdshader"),
		"collect_paths(true) finds core spatial shaders (%d found)" % all_paths.size())
	var uncached_old := false
	var has_remap := false
	var is_sorted := true
	var prev := ""
	for p in all_paths:
		if p.ends_with(".remap"):
			has_remap = true
		if p.get_file().ends_with("_old.gdshader") and not ResourceLoader.has_cached(p):
			uncached_old = true
		if prev != "" and p <= prev:
			is_sorted = false
		prev = p
	_check(not uncached_old, "collect_paths(true) skips uncached *_old.gdshader files")
	_check(not has_remap and is_sorted, "collect_paths(true) trims .remap, deduplicates, and sorts alphabetically")

	var loaded_paths := ShaderWarmup.collect_paths(false)
	var all_cached := true
	for p in loaded_paths:
		if not ResourceLoader.has_cached(p):
			all_cached = false
	_check(all_cached, "collect_paths(false) only keeps ResourceLoader-cached shaders (%d)" % loaded_paths.size())

	var extra_dir := "user://staged_warmup_extra_scan"
	var dummy_shader := "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.4); }\n"
	_write_text(extra_dir.path_join("alpha.gdshader"), dummy_shader)
	_write_text(extra_dir.path_join("legacy_old.gdshader"), dummy_shader)
	_write_text(extra_dir.path_join("sub/beta.gdshader"), dummy_shader)
	_write_text(extra_dir.path_join("sub/gamma.gdshader.remap"), "")
	_write_text(extra_dir.path_join(".hidden/ignored.gdshader"), dummy_shader)

	var with_extra := ShaderWarmup.collect_paths(true, [extra_dir, extra_dir, "user://does_not_exist_xyz"])
	_check(with_extra.has(extra_dir.path_join("alpha.gdshader"))
		and with_extra.has(extra_dir.path_join("sub/beta.gdshader"))
		and with_extra.has(extra_dir.path_join("sub/gamma.gdshader")),
		"collect_paths(true, extra_dirs) scans recursively and trims .remap")
	_check(not with_extra.has(extra_dir.path_join("legacy_old.gdshader"))
		and not with_extra.has(extra_dir.path_join(".hidden/ignored.gdshader")),
		"collect_paths(true, extra_dirs) skips uncached *_old and dot-dirs")
	var unique_check := {}
	for p in with_extra:
		unique_check[p] = true
	_check(unique_check.size() == with_extra.size(), "collect_paths deduplicates across repeated extra_dirs")

	var loaded_with_extra := ShaderWarmup.collect_paths(false, [extra_dir])
	_check(not loaded_with_extra.has(extra_dir.path_join("alpha.gdshader")),
		"collect_paths(false) does not scan extra_dirs")


func _test_weights_and_interleave() -> void:
	var inc_cache := {}
	var fm_info := ShaderWarmup._estimate_shader_info("res://shaders/factorio_material.gdshader", inc_cache)
	var wire_info := ShaderWarmup._estimate_shader_info("res://shaders/wire.gdshader", inc_cache)
	var fm_w := float(fm_info.get("weight", 0.0))
	var wire_w := float(wire_info.get("weight", 0.0))
	_check(bool(fm_info.get("heavy", false)) and fm_w >= ShaderWarmup.HEAVY_WEIGHT_THRESHOLD,
		"factorio_material.gdshader is flagged heavy (weight=%.1f)" % fm_w)
	_check(not bool(wire_info.get("heavy", true)) and wire_w < fm_w,
		"wire.gdshader is light and lighter than factorio_material (%.1f < %.1f)" % [wire_w, fm_w])

	var canvas_tmp := "user://staged_warmup_weight_canvas.gdshader"
	_write_text(canvas_tmp, "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(1.0); }\n")
	var canvas_info := ShaderWarmup._estimate_shader_info(canvas_tmp, inc_cache)
	_check(not bool(canvas_info.get("heavy", true)) and float(canvas_info.get("weight", 1.0)) <= 0.2,
		"canvas_item shader gets minimal weight (%.2f)" % float(canvas_info.get("weight", 1.0)))

	# Interleaving spreads heavy shaders out instead of clustering them consecutively.
	var items: Array[ShaderWarmup._WorkItem] = []
	for i in 12:
		items.append(ShaderWarmup._WorkItem.new(ShaderWarmup._ItemKind.SHADER, "res://a%d.gdshader" % i, "a%d" % i, 2.0, false))
	for i in 4:
		items.append(ShaderWarmup._WorkItem.new(ShaderWarmup._ItemKind.SHADER, "res://h%d.gdshader" % i, "h%d" % i, 50.0, true))
	var mixed := ShaderWarmup._interleave_heavy(items)
	var max_consec_heavy := 0
	var cur_consec := 0
	var first_heavy_idx := -1
	for i in mixed.size():
		if mixed[i].is_heavy:
			if first_heavy_idx == -1:
				first_heavy_idx = i
			cur_consec += 1
			max_consec_heavy = maxi(max_consec_heavy, cur_consec)
		else:
			cur_consec = 0
	_check(mixed.size() == items.size() and max_consec_heavy == 1 and first_heavy_idx >= 0 and first_heavy_idx <= 5,
		"interleave spreads heavy items (first=%d, max_consec=%d, total=%d)" % [first_heavy_idx, max_consec_heavy, mixed.size()])


func _test_shader_warmup_staged(holder: Node3D) -> void:
	ShaderWarmup.compile_mode = "safe"
	ShaderWarmup.warm_ahead = "off"  # the paced warm-up (--warm-ahead=off); the ahead one below
	ShaderWarmup.shaders.clear()
	ShaderWarmup.warmed_msec = -1
	ShaderWarmup.handled_by_boot = false
	var extra_load_dir := "user://staged_warmup_extra_load"
	var extra_path := extra_load_dir.path_join("staged_custom.gdshader")
	var canvas_path := extra_load_dir.path_join("canvas_only.gdshader")
	_write_text(extra_path, "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.2, 0.7, 0.3); }\n")
	_write_text(canvas_path, "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(1.0); }\n")
	var expected_paths := ShaderWarmup.collect_paths(true, [extra_load_dir])

	var staged: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [extra_load_dir], 25) as ShaderWarmup
	_check(staged != null, "begin_staged returns a staged ShaderWarmup node")
	_check(not staged.is_done(), "begin_staged is not done immediately after attachment")
	_check(staged.done_count == 0, "begin_staged starts with done_count == 0")
	_check(staged.total_count == expected_paths.size() + 2,
		"begin_staged total_count matches collected paths + 2 (%d vs %d)" % [staged.total_count, expected_paths.size() + 2])
	_check(staged.total_weight > float(staged.total_count),
		"begin_staged computes weighted total_weight > total_count (%.1f > %d)" % [staged.total_weight, staged.total_count])
	_check(is_equal_approx(staged.progress_fraction(), 0.0), "begin_staged starts with progress_fraction() == 0.0")
	_check(staged.get_child_count() == 0, "begin_staged does not synchronously create children in _ready()")
	_check(ShaderWarmup.shaders.is_empty(), "begin_staged does not synchronously load shaders in _ready()")
	_check(ShaderWarmup.warmed_msec == -1, "warmed_msec stays -1 until staged warmup finishes")

	var frames := 0
	var max_batches := 0
	var max_heavy_concurrent := 0
	var prev_done := 0
	var prev_frac := 0.0
	var monotonic := true
	var frac_monotonic := true
	while not staged.is_done() and frames < 1000:
		await process_frame
		frames += 1
		var dc := staged.done_count
		if dc < prev_done:
			monotonic = false
		prev_done = dc
		var pf := staged.progress_fraction()
		if pf + 0.0001 < prev_frac:
			frac_monotonic = false
		prev_frac = pf
		var ch := staged.get_child_count()
		if ch > max_batches:
			max_batches = ch
		var active_heavy := 0
		for b in staged._active_batches:
			if b.is_heavy:
				active_heavy += 1
		max_heavy_concurrent = maxi(max_heavy_concurrent, active_heavy)

	_check(staged.is_done(), "begin_staged reaches is_done() == true within frame limit (%d frames)" % frames)
	_check(frames > ShaderWarmup.STAGED_WARM_FRAMES + 1, "begin_staged steps across multiple frames (%d frames)" % frames)
	_check(staged.max_active_batches >= ShaderWarmup.COLD_MAX_ACTIVE_MIN and staged.max_active_batches <= ShaderWarmup.COLD_MAX_ACTIVE_MAX,
		"safe cold begin_staged caps max_active_batches (%d in %d..%d)" % [staged.max_active_batches, ShaderWarmup.COLD_MAX_ACTIVE_MIN, ShaderWarmup.COLD_MAX_ACTIVE_MAX])
	_check(max_batches <= staged.max_active_batches,
		"begin_staged keeps active batches within max_active_batches (%d <= %d)" % [max_batches, staged.max_active_batches])
	_check(max_heavy_concurrent <= 1, "safe cold begin_staged serializes heavy shaders (%d <= 1)" % max_heavy_concurrent)
	_check(monotonic and frac_monotonic and is_equal_approx(staged.progress_fraction(), 1.0),
		"begin_staged done_count and progress_fraction() advance monotonically to 1.0")
	_check(staged.done_count == staged.total_count,
		"begin_staged finishes with done_count == total_count (%d/%d)" % [staged.done_count, staged.total_count])
	_check(staged.get_child_count() == 0, "begin_staged frees all temporary batch nodes on completion (%d left)" % staged.get_child_count())
	_check(ShaderWarmup.warmed_msec >= 0, "begin_staged records ShaderWarmup.warmed_msec (%d)" % ShaderWarmup.warmed_msec)
	_check(staged.pipelines_compiled() >= 0, "pipelines_compiled() returns a non-negative integer")
	var only_spatial := not ShaderWarmup.shaders.is_empty()
	var loaded_extra := false
	var loaded_canvas := false
	for s in ShaderWarmup.shaders:
		if s.get_mode() != Shader.MODE_SPATIAL:
			only_spatial = false
		if s.resource_path == extra_path:
			loaded_extra = true
		if s.resource_path == canvas_path:
			loaded_canvas = true
	_check(only_spatial, "begin_staged populates ShaderWarmup.shaders with spatial shaders (%d)" % ShaderWarmup.shaders.size())
	_check(loaded_extra and not loaded_canvas, "begin_staged loads spatial shaders from extra_dirs and skips canvas_item shaders")
	staged.queue_free()
	await process_frame

	# Verify background_throttle = true completes cleanly without stalling.
	ShaderWarmup.warmed_msec = -1
	var bg: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [], 16) as ShaderWarmup
	bg.background_throttle = true
	var bg_frames := 0
	while not bg.is_done() and bg_frames < 1000:
		await process_frame
		bg_frames += 1
	_check(bg.is_done() and bg.done_count == bg.total_count and bg.get_child_count() == 0,
		"background_throttle=true finishes cleanly without starving (%d frames)" % bg_frames)
	bg.queue_free()
	await process_frame

	# Verify budget_ms = 0 still guarantees progress (>= 1 item/frame) and completes cleanly.
	ShaderWarmup.warmed_msec = -1
	var tight: ShaderWarmup = ShaderWarmup.begin_staged(holder, false, [], 0) as ShaderWarmup
	var tight_frames := 0
	# One item a frame here, so the label read each frame is every item's: with a budget, the last few
	# items (standard materials, then terrain & far chunks) can share a frame and the first is never seen.
	var saw_standard := false
	var saw_special := false
	while not tight.is_done() and tight_frames < 500:
		await process_frame
		tight_frames += 1
		var lbl := tight.current_label
		if lbl == "Standard materials":
			saw_standard = true
		elif lbl == "Terrain & far chunks":
			saw_special = true
	_check(tight.is_done() and tight.get_child_count() == 0 and tight.done_count == tight.total_count,
		"begin_staged with budget_ms=0 still advances >= 1 item/frame and frees batches (%d frames)" % tight_frames)
	_check(saw_standard and saw_special, "begin_staged updates current_label for standard materials and terrain/far chunks")
	tight.queue_free()
	await process_frame

	# Verify warm staged mode (include_all = false, budget > 0) uses WARM_MAX_ACTIVE and completes quickly.
	ShaderWarmup.warmed_msec = -1
	var warm: ShaderWarmup = ShaderWarmup.begin_staged(holder, false, [], 50) as ShaderWarmup
	_check(warm.max_active_batches == ShaderWarmup.WARM_MAX_ACTIVE,
		"warm begin_staged uses WARM_MAX_ACTIVE (%d == %d)" % [warm.max_active_batches, ShaderWarmup.WARM_MAX_ACTIVE])
	var warm_frames := 0
	while not warm.is_done() and warm_frames < 500:
		await process_frame
		warm_frames += 1
	_check(warm.is_done() and warm.get_child_count() == 0 and warm.done_count == warm.total_count,
		"warm begin_staged finishes cleanly and frees batches (%d frames)" % warm_frames)
	warm.queue_free()
	await process_frame

	# Verify --shader-compile=fast restores legacy concurrency limits.
	ShaderWarmup.compile_mode = "fast"
	var fast_cold: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [], 35) as ShaderWarmup
	var fast_warm: ShaderWarmup = ShaderWarmup.begin_staged(holder, false, [], 50) as ShaderWarmup
	_check(fast_cold.max_active_batches >= ShaderWarmup.FAST_COLD_MAX_ACTIVE_MIN
		and fast_cold.max_active_batches <= ShaderWarmup.FAST_COLD_MAX_ACTIVE_MAX,
		"--shader-compile=fast uses legacy cold concurrency (%d)" % fast_cold.max_active_batches)
	_check(fast_warm.max_active_batches == ShaderWarmup.FAST_WARM_MAX_ACTIVE,
		"--shader-compile=fast uses FAST_WARM_MAX_ACTIVE (%d == %d)" % [fast_warm.max_active_batches, ShaderWarmup.FAST_WARM_MAX_ACTIVE])
	fast_cold.queue_free()
	fast_warm.queue_free()
	ShaderWarmup.compile_mode = "safe"
	await process_frame
	ShaderWarmup.warm_ahead = "on"


## --warm-ahead=on: every shader's threaded load asked for in begin_staged, items made hidden as they
## arrive and none shown before all have arrived, then shown a few a frame and freed.
func _test_warm_ahead(holder: Node3D) -> void:
	ShaderWarmup.compile_mode = "safe"
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	ShaderWarmup.warmed_msec = -1
	_check(ShaderWarmup.uses_ahead(true, 16) and not ShaderWarmup.uses_ahead(false, 16) and not ShaderWarmup.uses_ahead(true, 0),
		"uses_ahead: only an `all`/cold warm-up with a budget")
	ShaderWarmup.compile_mode = "old"
	_check(not ShaderWarmup.uses_ahead(true, 16), "--shader-compile=old keeps the old pacing")
	ShaderWarmup.compile_mode = "safe"
	ShaderWarmup.warm_ahead = "off"
	_check(not ShaderWarmup.uses_ahead(true, 16), "--warm-ahead=off keeps the paced warm-up")
	var paced: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [], 16) as ShaderWarmup
	_check(paced.warm_phase == "" and paced._threaded_paths.size() <= 2,
		"--warm-ahead=off asks for 1-2 shaders ahead (%d)" % paced._threaded_paths.size())
	paced.stop_staged()
	paced.queue_free()
	await process_frame
	var settle := 0
	while not ShaderWarmup.left_loading.is_empty() and settle < 600:  # its look-ahead load, left in flight
		await process_frame
		settle += 1
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	# Shaders of the test's own, so some are surely not in the resource cache yet.
	var dir := "user://warm_ahead_main"
	for i in 8:
		_write_text(dir.path_join("m%02d.gdshader" % i), "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.1, %f, 0.2); }\n" % (float(i) / 8.0))
	var uncached := 0
	for p in ShaderWarmup.collect_paths(true, [dir]):
		if not ResourceLoader.has_cached(p):
			uncached += 1
	var w: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [dir], 16) as ShaderWarmup
	_check(w.warm_phase == "arrive", "warm-ahead starts in the arrive phase")
	_check(w._threaded_paths.size() == uncached and uncached > 2,
		"warm-ahead asks for every uncached shader at once (%d of %d)" % [w._threaded_paths.size(), uncached])
	var frames := 0
	var shown_before_all := false
	var max_hidden := 0
	var max_made_frame := 0
	var max_shown_frame := 0
	var prev_arrived := 0
	var prev_shown := 0
	var prev_frac := 0.0
	var frac_monotonic := true
	var saw_show := false
	var early_special := false
	_check(w.ahead_requested == w._threaded_paths.size() and w.ahead_requested + w.ahead_cached + w.ahead_adopted + w.ahead_refused == w._pending_shaders,
		"warm-ahead counts requested/cached loads (%d + %d of %d)" % [w.ahead_requested, w.ahead_cached, w._pending_shaders])
	while not w.is_done() and frames < 2000:
		await process_frame
		frames += 1
		if w.warm_phase == "arrive":
			if w._pending_shaders > 0:
				for b in w._hidden:
					if b.label == "Standard materials" or b.label == "Terrain & far chunks":
						early_special = true
			for b in w._hidden:
				if is_instance_valid(b.node) and b.node.visible:
					shown_before_all = true
			if not w._active_batches.is_empty():
				shown_before_all = true
		if w.warm_phase == "show":
			saw_show = true
		max_hidden = maxi(max_hidden, w._hidden.size())
		max_made_frame = maxi(max_made_frame, w.arrived_count - prev_arrived)
		max_shown_frame = maxi(max_shown_frame, w.shown_count - prev_shown)
		prev_arrived = w.arrived_count
		prev_shown = w.shown_count
		var pf := w.progress_fraction()
		if pf + 0.0001 < prev_frac:
			frac_monotonic = false
		prev_frac = pf
	_check(w.is_done(), "warm-ahead finishes (%d frames)" % frames)
	_check(saw_show and not shown_before_all, "warm-ahead shows nothing before every item has arrived")
	_check(max_hidden > 1, "warm-ahead keeps several items hidden at once (%d)" % max_hidden)
	_check(not early_special, "warm-ahead makes Standard materials / Terrain & far chunks only after every shader arrived")
	_check(max_shown_frame <= ShaderWarmup.AHEAD_REVEAL_PER_FRAME,
		"warm-ahead shows at most %d items a frame (%d)" % [ShaderWarmup.AHEAD_REVEAL_PER_FRAME, max_shown_frame])
	_check(max_made_frame <= ShaderWarmup.AHEAD_PER_FRAME + ShaderWarmup.AHEAD_SKIPS_PER_FRAME,
		"warm-ahead makes a few items a frame (%d)" % max_made_frame)
	_check(w.arrived_count == w.total_count and w.done_count == w.total_count,
		"warm-ahead counts every item arrived and done (%d, %d of %d)" % [w.arrived_count, w.done_count, w.total_count])
	_check(frac_monotonic and is_equal_approx(w.progress_fraction(), 1.0), "warm-ahead progress rises to 1.0")
	_check(w.get_child_count() == 0 and w._hidden.is_empty() and w._threaded_paths.is_empty(),
		"warm-ahead frees every item and collects every load (%d children, %d loads)" % [w.get_child_count(), w._threaded_paths.size()])
	_check(ShaderWarmup.warmed_msec >= 0, "warm-ahead records warmed_msec")
	w.queue_free()
	await process_frame


## background_throttle in the ahead path: one item made and one shown a frame, and it still finishes.
func _test_warm_ahead_throttle(holder: Node3D) -> void:
	ShaderWarmup.compile_mode = "safe"
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	var dir := "user://warm_ahead_throttle"
	for i in 6:
		_write_text(dir.path_join("t%02d.gdshader" % i), "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(%f, 0.3, 0.1); }\n" % (float(i) / 6.0))
	var w: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [dir], 16) as ShaderWarmup
	w.background_throttle = true
	var frames := 0
	var max_made := 0
	var max_shown := 0
	var prev_a := 0
	var prev_s := 0
	while not w.is_done() and frames < 3000:
		await process_frame
		frames += 1
		max_made = maxi(max_made, w.arrived_count - prev_a)
		max_shown = maxi(max_shown, w.shown_count - prev_s)
		prev_a = w.arrived_count
		prev_s = w.shown_count
	_check(w.is_done(), "throttled warm-ahead finishes (%d frames)" % frames)
	_check(max_shown <= 1, "throttled warm-ahead shows one item a frame (%d)" % max_shown)
	_check(max_made <= 1 + ShaderWarmup.AHEAD_SKIPS_PER_FRAME, "throttled warm-ahead makes one item a frame (%d)" % max_made)
	_check(w.get_child_count() == 0 and w._hidden.is_empty(), "throttled warm-ahead frees every item")
	w.queue_free()
	await process_frame


## Skip in the middle of warm-ahead: finished loads collected, those in flight left (never waited on)
## and collected later or adopted by the next warm-up, the hidden items freed.
func _test_warm_ahead_stop(holder: Node3D) -> void:
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	ShaderWarmup.warmed_msec = -1
	# Fresh loads: these shaders are cached by the test above, so use files of the test's own.
	var dir := "user://warm_ahead_stop"
	for i in 12:
		_write_text(dir.path_join("s%02d.gdshader" % i), "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(%f); }\n" % (float(i) / 12.0))
	var w: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [dir], 16) as ShaderWarmup
	var asked := w._threaded_paths.size()
	await process_frame
	await process_frame
	var hidden_nodes: Array = []
	for b in w._hidden:
		hidden_nodes.append(b.node)
	var in_flight := 0
	for p in w._threaded_paths.keys():
		if ResourceLoader.load_threaded_get_status(str(p)) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			in_flight += 1
	var collected := w.stop_staged()
	_check(asked >= 12, "warm-ahead asked for the extra dir's shaders too (%d)" % asked)
	_check(w.is_done() and w._threaded_paths.is_empty() and w._hidden.is_empty() and w._pending.is_empty(),
		"stop_staged leaves no pending load, hidden item or pending item (%d collected)" % collected)
	_check(ShaderWarmup.left_loading.size() <= in_flight,
		"stop_staged leaves only loads in flight to finish on their own (%d left, %d were in flight)" % [ShaderWarmup.left_loading.size(), in_flight])
	var left_frames := 0
	while not ShaderWarmup.left_loading.is_empty() and left_frames < 600:
		await process_frame
		left_frames += 1
	_check(ShaderWarmup.left_loading.is_empty() and ShaderWarmup._left_tree == null,
		"loads a Skip left in flight are collected once finished (%d left after %d frames)" % [ShaderWarmup.left_loading.size(), left_frames])
	var pending_any := false
	for i in 12:
		var p := dir.path_join("s%02d.gdshader" % i)
		if ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			pending_any = true
	_check(not pending_any, "after the Skip: no threaded load still in progress")
	await process_frame
	var alive := 0
	for n in hidden_nodes:
		if is_instance_valid(n):
			alive += 1
	_check(alive == 0 and w.get_child_count() == 0, "stop_staged frees the hidden items (%d alive, %d children)" % [alive, w.get_child_count()])
	var frames_after := 0
	while frames_after < 5:
		await process_frame
		frames_after += 1
	_check(w.get_child_count() == 0, "nothing is made after stop_staged")
	w.queue_free()
	await process_frame
	await _test_warm_ahead_stop_blocking(holder)
	await _test_warm_ahead_adopt(holder)


## A Skip never waits on a load in flight: a big shader's threaded load still running is left, not got.
func _test_warm_ahead_stop_blocking(holder: Node3D) -> void:
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	var dir := "user://warm_ahead_stop_big"
	# Large shader texts so their loads (parse + the renderer's compile) are still running at the Skip.
	var body := ""
	for k in 1500:
		var fn_line: String = "float f%d(float x) { return sin(x * %d.0) + cos(x * %d.5); }\n" % [k, k + 1, k]
		body += fn_line
	for i in 10:
		_write_text(dir.path_join("b%02d.gdshader" % i), "shader_type spatial;\n" + body + "void fragment() { ALBEDO = vec3(f%d(UV.x) * %f); }\n" % [i, float(i) / 10.0])
	var w: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [dir], 16) as ShaderWarmup
	var in_flight := 0
	for p in w._threaded_paths.keys():
		if ResourceLoader.load_threaded_get_status(str(p)) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			in_flight += 1
	var t0 := Time.get_ticks_usec()
	w.stop_staged()
	var stop_us := Time.get_ticks_usec() - t0
	_check(ShaderWarmup.left_loading.size() <= in_flight and (in_flight == 0 or not ShaderWarmup.left_loading.is_empty()),
		"an early Skip gets none of the loads in flight (%d left of %d)" % [ShaderWarmup.left_loading.size(), in_flight])
	print("warm-ahead early stop: %d loads in flight, stop_staged %d us" % [in_flight, stop_us])
	var frames := 0
	while not ShaderWarmup.left_loading.is_empty() and frames < 1200:
		await process_frame
		frames += 1
	_check(ShaderWarmup.left_loading.is_empty(), "the early Skip's loads are collected later (%d frames)" % frames)
	w.queue_free()
	await process_frame


## The next staged warm-up (the menu's) adopts a load a Skip left in flight instead of asking twice.
func _test_warm_ahead_adopt(holder: Node3D) -> void:
	ShaderWarmup.warm_ahead = "on"
	ShaderWarmup.shaders.clear()
	var dir := "user://warm_ahead_adopt"
	var p := dir.path_join("a00.gdshader")
	_write_text(p, "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.7, 0.2, 0.4); }\n")
	_check(ResourceLoader.load_threaded_request(p, "Shader") == OK, "adopt: threaded request made")
	ShaderWarmup.left_loading[p] = true
	var w: ShaderWarmup = ShaderWarmup.begin_staged(holder, true, [dir], 16) as ShaderWarmup
	_check(w.ahead_adopted == 1 and w._threaded_paths.has(p) and not ShaderWarmup.left_loading.has(p),
		"the next warm-up adopts the Skip's load (%d adopted)" % w.ahead_adopted)
	var frames := 0
	while not w.is_done() and frames < 2000:
		await process_frame
		frames += 1
	_check(w.is_done() and ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_INVALID_RESOURCE,
		"the adopted load is collected by its warm-up (status %d)" % ResourceLoader.load_threaded_get_status(p))
	w.queue_free()
	await process_frame


func _test_shader_warmup_legacy(holder: Node3D) -> void:
	ShaderWarmup.shaders.clear()
	ShaderWarmup.mode = "loaded"
	ShaderWarmup.warmed_msec = -1
	ShaderWarmup.handled_by_boot = false
	var warm_node := ShaderWarmup.start(holder)
	_check(warm_node != null, "legacy ShaderWarmup.start() returns a Node3D when enabled")
	_check(not ShaderWarmup.shaders.is_empty(), "legacy ShaderWarmup.start() populates shaders synchronously when empty")
	var has_color_mm := false
	var has_far_mesh := false
	var has_far_crown := false
	if warm_node != null:
		for ch in warm_node.get_children():
			if ch is MultiMeshInstance3D and ch.multimesh != null and ch.multimesh.use_colors:
				has_color_mm = true
			elif ch is MeshInstance3D and ch.mesh != null and ch.mesh.get_surface_count() == 1:
				if ch.mesh.surface_get_material(0) == FarChunks.material():
					has_far_mesh = true
				elif ch.mesh.surface_get_material(0) == FarChunks.crown_material():
					has_far_crown = true
	_check(has_color_mm and has_far_mesh and has_far_crown,
		"legacy ShaderWarmup.start() synchronously builds children in _ready()")
	_check(ShaderWarmup.warmed_msec >= 0, "legacy ShaderWarmup.start() records warmed_msec")
	if warm_node != null:
		for i in ShaderWarmup.WARM_FRAMES + 3:
			await process_frame
			if not is_instance_valid(warm_node):
				break
		_check(not is_instance_valid(warm_node), "legacy ShaderWarmup frees itself after WARM_FRAMES")

	ShaderWarmup.warmed_msec = -1
	ShaderWarmup.handled_by_boot = true
	_check(ShaderWarmup.start(holder) == null, "ShaderWarmup.start() returns null when handled_by_boot is true")
	ShaderWarmup.handled_by_boot = false
	ShaderWarmup.mode = "off"
	_check(ShaderWarmup.start(holder) == null, "ShaderWarmup.start() returns null when mode == 'off'")
	ShaderWarmup.mode = "loaded"
	ShaderWarmup.warmed_msec = 42
	_check(ShaderWarmup.start(holder) == null, "ShaderWarmup.start() returns null when warmed_msec >= 0")


func _test_process_ahead_heavy_pacing(holder: Node3D) -> void:
	var w := ShaderWarmup.new()
	w._staged = true
	w._ahead = true
	w.warm_phase = "show"
	w._safe_mode = false
	w.background_throttle = false
	w._budget_ms = 100
	holder.add_child(w)
	for i in 3:
		var n := Node3D.new()
		n.visible = false
		w.add_child(n)
		w._hidden.append(ShaderWarmup._ActiveBatch.new(n, "heavy-%d" % i, 10.0, true, 3))
	w._process_ahead()
	_check(w.shown_count == 1 and w._active_batches.size() == 1 and w._hidden.size() == 2,
		"_process_ahead heavy pacing: reveals at most 1 is_heavy batch per step (shown=%d active=%d hidden=%d)" % [
			w.shown_count, w._active_batches.size(), w._hidden.size()])
	w._process_ahead()
	_check(w.shown_count == 1 and w._active_batches.size() == 1 and w._hidden.size() == 2,
		"_process_ahead heavy pacing: holds next is_heavy while active heavy batch is still warming")
	w._process_ahead()
	w._process_ahead()
	_check(w.shown_count == 2 and w._hidden.size() == 1,
		"_process_ahead heavy pacing: reveals next is_heavy one-at-a-time once previous completes (shown=%d)" % w.shown_count)
	w.free()


func _test_render_warm(holder: Node3D) -> void:
	var render_finished_was := RenderWarm.finished
	RenderWarm.done = false
	RenderWarm.finished = false
	_check(RenderWarm.WARM_FRAMES == 4, "RenderWarm.WARM_FRAMES remains 4")
	_check(RenderWarm.begin_staged(holder) == null, "RenderWarm.begin_staged() returns null cleanly in headless mode")
	_check(not RenderWarm.done, "RenderWarm.done stays false when begin_staged() skips headless")
	_check(RenderWarm.start(holder) == null, "legacy RenderWarm.start() returns null cleanly in headless mode")
	RenderWarm.done = true
	_check(RenderWarm.begin_staged(holder) == null, "RenderWarm.begin_staged() returns null when RenderWarm.done is true")
	RenderWarm.done = false

	# 1. Legacy single-step Phase 3 under --render-warm-split=off --pipe-warm-complete=off.
	Switches.set_test_args(PackedStringArray(["--render-warm-split=off", "--pipe-warm-complete=off"]))
	_check(not RenderWarm.split_on() and not RenderWarm.complete_on(), "--render-warm-split=off --pipe-warm-complete=off restores legacy 4-step RenderWarm")
	var rw_off := RenderWarm.new()
	_check(rw_off.total_count == (4 if RenderWarm.item_warm_on() else 3) and rw_off.done_count == 0
		and rw_off.current_label == "" and not rw_off.is_done(),
		"RenderWarm exposes staged progress defaults cleanly (--render-warm-split=off --pipe-warm-complete=off)")
	rw_off._staged = true
	holder.add_child(rw_off)
	_check(rw_off._vp != null and is_instance_valid(rw_off._vp), "RenderWarm staged creates SubViewport in _ready()")

	await process_frame
	_check(rw_off.done_count == 1 and rw_off.current_label == "Post-processing effects" and not rw_off.is_done(),
		"RenderWarm staged phase 0 sets up post-processing effects")
	await process_frame
	_check(rw_off.done_count == 2 and rw_off.current_label == "Hover & fluid overlays" and not rw_off.is_done(),
		"RenderWarm staged phase 1 sets up hover & fluid overlays")
	await process_frame
	_check(rw_off.done_count == 3 and rw_off.current_label == "Alt-mode GPU icons" and not rw_off.is_done() and not RenderWarm.done,
		"RenderWarm staged phase 2 sets up Alt-mode GPU icons before hold frames")

	await process_frame
	_check(rw_off.done_count == 4 and rw_off.current_label == "Item & character pipelines" and not rw_off.is_done(),
		"RenderWarm staged phase 3 sets up the item and character formats (single-step)")

	for i in RenderWarm.WARM_FRAMES - 1:
		await process_frame
		_check(not rw_off.is_done() and not RenderWarm.done,
			"RenderWarm staged holds during frame %d of %d" % [i + 1, RenderWarm.WARM_FRAMES])
	await process_frame
	_check(rw_off.is_done() and RenderWarm.done and rw_off._vp == null,
		"RenderWarm staged marks done and frees SubViewport after WARM_FRAMES")
	rw_off.queue_free()
	await process_frame

	# 2. Default split + complete Phase 3 (3a/3b/3c+ + FX/UI/rocket + Terrain/horizon/character).
	Switches.set_test_args(PackedStringArray())
	RenderWarm.done = false
	RenderWarm.finished = false
	_check(RenderWarm.split_on() and RenderWarm.complete_on(), "--render-warm-split and --pipe-warm-complete default to true")
	var rw := RenderWarm.new()
	var want_total: int = ((3 + 2 + RenderWarm._entity_chunks()) if RenderWarm.item_warm_on() else 3) + 2
	_check(rw.total_count == want_total, "RenderWarm split+complete total_count == %d (got %d)" % [want_total, rw.total_count])
	rw._staged = true
	holder.add_child(rw)
	var labels: Array[String] = []
	var max_split_frames := 0
	while not rw.is_done() and max_split_frames < 64:
		await process_frame
		max_split_frames += 1
		if rw.current_label != "" and (labels.is_empty() or labels[-1] != rw.current_label):
			labels.append(rw.current_label)
	_check(rw.is_done() and RenderWarm.done and rw._vp == null and rw.done_count == rw.total_count,
		"RenderWarm split+complete mode finishes and frees SubViewport (frames=%d, %d/%d)" % [max_split_frames, rw.done_count, rw.total_count])
	if RenderWarm.item_warm_on():
		_check(labels.has("Item & character pipelines") and labels.has("Shadow-only pipelines")
			and labels.has("Entity pipelines (1/3)") and labels.has("Entity pipelines (3/3)")
			and labels.has("FX, UI & rocket pipelines") and labels.has("Terrain, horizon & character pipelines"),
			"RenderWarm split+complete steps Phase 3 -> Shadow -> Entity -> FX/UI/rocket -> Terrain/horizon/character (%s)" % [labels])
	_check(int(RenderWarm.last_warm_stats.get("complete_fx_surfaces", 0)) >= 20
		and int(RenderWarm.last_warm_stats.get("complete_world_surfaces", 0)) >= 18,
		"RenderWarm split+complete records FX & world surface counts (%s)" % [RenderWarm.last_warm_stats])
	rw.queue_free()
	await process_frame

	# 3. Unsplit + complete (--render-warm-split=off --pipe-warm-complete=on): single-step Phase 7.
	Switches.set_test_args(PackedStringArray(["--render-warm-split=off", "--pipe-warm-complete=on"]))
	RenderWarm.done = false
	RenderWarm.finished = false
	var rw_unsplit := RenderWarm.new()
	var want_unsplit: int = (4 if RenderWarm.item_warm_on() else 3) + 1
	_check(rw_unsplit.total_count == want_unsplit,
		"RenderWarm unsplit+complete total_count == %d (got %d)" % [want_unsplit, rw_unsplit.total_count])
	rw_unsplit._staged = true
	holder.add_child(rw_unsplit)
	var unsplit_labels: Array[String] = []
	var unsplit_frames := 0
	while not rw_unsplit.is_done() and unsplit_frames < 64:
		await process_frame
		unsplit_frames += 1
		if rw_unsplit.current_label != "" and (unsplit_labels.is_empty() or unsplit_labels[-1] != rw_unsplit.current_label):
			unsplit_labels.append(rw_unsplit.current_label)
	_check(rw_unsplit.is_done() and RenderWarm.done and rw_unsplit._vp == null and rw_unsplit.done_count == rw_unsplit.total_count,
		"RenderWarm unsplit+complete finishes cleanly (frames=%d, %d/%d)" % [unsplit_frames, rw_unsplit.done_count, rw_unsplit.total_count])
	_check(unsplit_labels.has("World, FX & rocket pipelines") and not unsplit_labels.has("Terrain, horizon & character pipelines"),
		"RenderWarm unsplit+complete runs combined Phase 7 (%s)" % [unsplit_labels])
	_check(int(RenderWarm.last_warm_stats.get("complete_fx_surfaces", 0)) >= 20
		and int(RenderWarm.last_warm_stats.get("complete_world_surfaces", 0)) >= 18
		and (not RenderWarm.item_warm_on() or int(RenderWarm.last_warm_stats.get("primary_surfaces", 0)) > 0),
		"RenderWarm unsplit+complete merges FX/world stats without losing item stats (%s)" % [RenderWarm.last_warm_stats])
	rw_unsplit.queue_free()
	await process_frame

	# 4. Split + legacy off (--render-warm-split=on --pipe-warm-complete=off): skips Phases 7 & 8.
	Switches.set_test_args(PackedStringArray(["--render-warm-split=on", "--pipe-warm-complete=off"]))
	RenderWarm.done = false
	RenderWarm.finished = false
	var rw_split_off := RenderWarm.new()
	var want_split_off: int = (3 + 2 + RenderWarm._entity_chunks()) if RenderWarm.item_warm_on() else 3
	_check(rw_split_off.total_count == want_split_off,
		"RenderWarm split+complete=off total_count == %d (got %d)" % [want_split_off, rw_split_off.total_count])
	rw_split_off._staged = true
	holder.add_child(rw_split_off)
	var split_off_labels: Array[String] = []
	var split_off_frames := 0
	while not rw_split_off.is_done() and split_off_frames < 64:
		await process_frame
		split_off_frames += 1
		if rw_split_off.current_label != "" and (split_off_labels.is_empty() or split_off_labels[-1] != rw_split_off.current_label):
			split_off_labels.append(rw_split_off.current_label)
	_check(rw_split_off.is_done() and RenderWarm.done and rw_split_off._vp == null and rw_split_off.done_count == rw_split_off.total_count,
		"RenderWarm split+complete=off finishes cleanly (frames=%d, %d/%d)" % [split_off_frames, rw_split_off.done_count, rw_split_off.total_count])
	_check(not split_off_labels.has("FX, UI & rocket pipelines")
		and not split_off_labels.has("Terrain, horizon & character pipelines")
		and not split_off_labels.has("World, FX & rocket pipelines"),
		"RenderWarm split+complete=off skips Phases 7 & 8 (%s)" % [split_off_labels])
	rw_split_off.queue_free()
	await process_frame

	# 5. Item warm off + complete on (both split=on and split=off): Phase 2 jumps cleanly to Phase 7.
	for sp_mode: String in ["on", "off"]:
		Switches.set_test_args(PackedStringArray(["--item-pipeline-warm=off", "--render-warm-split=" + sp_mode, "--pipe-warm-complete=on"]))
		RenderWarm.done = false
		RenderWarm.finished = false
		var rw_ni := RenderWarm.new()
		var want_ni: int = 5 if sp_mode == "on" else 4
		_check(rw_ni.total_count == want_ni,
			"RenderWarm item=off split=%s complete=on total_count == %d (got %d)" % [sp_mode, want_ni, rw_ni.total_count])
		rw_ni._staged = true
		holder.add_child(rw_ni)
		var ni_labels: Array[String] = []
		var ni_frames := 0
		while not rw_ni.is_done() and ni_frames < 64:
			await process_frame
			ni_frames += 1
			if rw_ni.current_label != "" and (ni_labels.is_empty() or ni_labels[-1] != rw_ni.current_label):
				ni_labels.append(rw_ni.current_label)
		_check(rw_ni.is_done() and RenderWarm.done and rw_ni._vp == null and rw_ni.done_count == rw_ni.total_count,
			"RenderWarm item=off split=%s complete=on finishes cleanly (frames=%d, %d/%d)" % [sp_mode, ni_frames, rw_ni.done_count, rw_ni.total_count])
		_check(not ni_labels.has("Item & character pipelines"),
			"RenderWarm item=off split=%s complete=on skips item stage (%s)" % [sp_mode, ni_labels])
		if sp_mode == "on":
			_check(ni_labels.has("FX, UI & rocket pipelines") and ni_labels.has("Terrain, horizon & character pipelines"),
				"RenderWarm item=off split=on runs Phases 7 & 8 (%s)" % [ni_labels])
		else:
			_check(ni_labels.has("World, FX & rocket pipelines"),
				"RenderWarm item=off split=off runs combined Phase 7 (%s)" % [ni_labels])
		rw_ni.queue_free()
		await process_frame

	# 6. Non-staged RenderWarm under --pipe-warm-complete=on (both item-warm on and off) completes and populates stats cleanly.
	Switches.set_test_args(PackedStringArray(["--item-pipeline-warm=off", "--pipe-warm-complete=on"]))
	RenderWarm.last_warm_stats = {}
	var rw_sync_ni := RenderWarm.new()
	holder.add_child(rw_sync_ni)
	_check(int(RenderWarm.last_warm_stats.get("complete_fx_surfaces", 0)) >= 20
		and int(RenderWarm.last_warm_stats.get("complete_world_surfaces", 0)) >= 18
		and int(RenderWarm.last_warm_stats.get("primary_surfaces", -1)) == 0,
		"RenderWarm non-staged item=off complete=on populates full last_warm_stats via _finish_item_stats (%s)" % [RenderWarm.last_warm_stats])
	rw_sync_ni.queue_free()
	await process_frame

	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var rw_sync := RenderWarm.new()
	holder.add_child(rw_sync)
	var sync_frames := 0
	while is_instance_valid(rw_sync) and not rw_sync.is_queued_for_deletion() and sync_frames < 20:
		await process_frame
		sync_frames += 1
	_check(sync_frames <= RenderWarm.WARM_FRAMES + 2 and (not is_instance_valid(rw_sync) or rw_sync.is_queued_for_deletion()),
		"RenderWarm non-staged complete=on finishes and frees itself cleanly (frames=%d)" % sync_frames)
	await process_frame

	# 7. ShaderWarmup._standard_materials() and _add_special_meshes() respect --pipe-warm-complete=on|off.
	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on"]))
	var mats_on: Array[Material] = ShaderWarmup._standard_materials()
	_check(mats_on.size() == 4 and mats_on[3] is StandardMaterial3D
		and (mats_on[3] as StandardMaterial3D).blend_mode == BaseMaterial3D.BLEND_MODE_ADD,
		"ShaderWarmup._standard_materials adds SiloBeacons additive StandardMaterial3D when complete=on (%d)" % mats_on.size())
	var sp_on := Node3D.new()
	ShaderWarmup._add_special_meshes(sp_on)
	var ground_sh0_on := false
	var dh_sh0_4surf_on := false
	for ch: Node in sp_on.get_children():
		if ch is MeshInstance3D:
			var mi := ch as MeshInstance3D
			if mi.mesh != null and mi.mesh.get_surface_count() >= 2 and mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
				var m0 := mi.mesh.surface_get_material(0) as ShaderMaterial
				if m0 != null and m0.shader != null:
					var spath: String = m0.shader.resource_path
					if spath.ends_with("lod_solid.gdshader") and mi.mesh.get_surface_count() == 4:
						dh_sh0_4surf_on = true
					elif spath.contains("terrain") or spath.contains("water"):
						ground_sh0_on = true
	_check(ground_sh0_on and dh_sh0_4surf_on,
		"ShaderWarmup._add_special_meshes sets ground sh0 and adds 4-surface DH LOD mesh when complete=on (ground=%s, dh=%s)" % [ground_sh0_on, dh_sh0_4surf_on])
	sp_on.free()

	Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=off"]))
	var mats_off: Array[Material] = ShaderWarmup._standard_materials()
	_check(mats_off.size() == 3, "ShaderWarmup._standard_materials restores 3 legacy materials when complete=off (%d)" % mats_off.size())
	var sp_off := Node3D.new()
	ShaderWarmup._add_special_meshes(sp_off)
	var ground_sh1_off := false
	var saw_dh_off := false
	for ch: Node in sp_off.get_children():
		if ch is MeshInstance3D:
			var mi := ch as MeshInstance3D
			if mi.mesh != null and mi.mesh.get_surface_count() >= 1:
				var m0 := mi.mesh.surface_get_material(0) as ShaderMaterial
				if m0 != null and m0.shader != null:
					var spath: String = m0.shader.resource_path
					if spath.ends_with("lod_solid.gdshader"):
						saw_dh_off = true
					elif (spath.contains("terrain") or spath.contains("water")) and mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON:
						ground_sh1_off = true
	_check(ground_sh1_off and not saw_dh_off,
		"ShaderWarmup._add_special_meshes restores legacy ground sh1 and omits DH LOD mesh when complete=off (ground_sh1=%s, dh=%s)" % [ground_sh1_off, saw_dh_off])
	sp_off.free()

	Switches.reset_cache()
	RenderWarm.finished = render_finished_was
