extends SceneTree
## Headless unit tests for DebugProbesNative and its GDScript callers:
##   godot --headless --audio-driver Dummy --path client -s res://tests/debug_probes_native_test.gd

const DebugOverlay := preload("res://scripts/debug/debug_overlay.gd")
const RenderStats := preload("res://scripts/debug/render_stats.gd")
const LodDump := preload("res://scripts/debug/lod_dump.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var StutterProbe: Script
var SoakProbe: Script
var UpdateOverlay: Script
var DebugMenu: Script
var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("PASS: ", what)


func _test_ring_histogram_and_pct(nat: RefCounted) -> void:
	nat.ring_reset(4)
	check(nat.ring_size() == 4, "ring_reset sets capacity 4")
	nat.ring_push(10.0)
	nat.ring_push(20.0)
	nat.ring_push(40.0)
	nat.ring_push(60.0)
	nat.ring_push(15.0)  # wraps around, overwrites 10.0 -> [15, 20, 40, 60]
	nat.ring_push(NAN)   # clamped to 0.0 (ignored in plot/histogram) -> [0, 20, 40, 60]
	var plot: Dictionary = nat.ring_plot_data(300.0, 100.0, 50.0)
	check(bool(plot.get("has_data", false)), "ring_plot_data reports has_data after wrap and NaN")
	var pts: PackedVector2Array = plot.get("points", PackedVector2Array())
	check(pts.size() == 3, "ring_plot_data skips non-positive entries (got %d)" % pts.size())
	check(is_equal_approx(float(plot.get("p50", 0.0)), 40.0) and is_equal_approx(float(plot.get("worst", 0.0)), 60.0),
		"ring_plot_data p50/worst match wrapped buffer: %s" % [plot])
	var hist: PackedInt32Array = nat.ring_histogram(PackedFloat64Array([16.7, 33.0, 50.0]))
	check(hist.size() == 4 and hist[0] == 1 and hist[1] == 0 and hist[2] == 1 and hist[3] == 1,
		"ring_histogram bins [<=16.7, <=33, <=50, >50]: %s" % [hist])
	check(nat.classify_frame_spike(10.0) == 0 and nat.classify_frame_spike(25.0) == 1
		and nat.classify_frame_spike(40.0) == 2 and nat.classify_frame_spike(75.0) == 3
		and nat.classify_frame_spike(NAN) == 0,
		"classify_frame_spike handles all buckets and NaN")
	check(is_equal_approx(float(nat.pct([50.0, 10.0, 30.0, 20.0, 40.0], 0.5)), 30.0), "pct(0.5) returns median")
	check(is_equal_approx(float(nat.pct([], 0.99)), 0.0), "pct on empty array returns 0.0")
	check(is_equal_approx(float(nat.pct_floor(PackedFloat64Array([10.0, 20.0, 30.0, 40.0]), 0.5)), 30.0),
		"pct_floor matches SoakProbe._pct")
	var top: Array = nat.sort_top_counts({"a": 3, "b": 10, "c": 7}, 2)
	check(top.size() == 2 and str(top[0][1]) == "b" and int(top[0][0]) == 10 and str(top[1][1]) == "c",
		"sort_top_counts sorts descending and slices")


func _test_debug_overlay_and_render_stats(nat: RefCounted) -> void:
	check(DebugOverlay.addon_id_of("Addon_terrain_elevation") == "terrain-elevation", "addon_id_of matches")
	check(DebugOverlay.spike_arg_ms(PackedStringArray(["--spike-log=45"])) == 45.0, "spike_arg_ms parses value")
	check(DebugOverlay.spike_arg_ms(PackedStringArray(["--spike-log"])) == 33.0, "spike_arg_ms default")
	check(DebugOverlay.spike_arg_ms(PackedStringArray([])) == -1.0, "spike_arg_ms absent")
	check(DebugOverlay.spike_arg_path(PackedStringArray(["--spike-log-path=user://x.log"])) == "user://x.log",
		"spike_arg_path parses custom path")
	check(nat.format_big(2500000) == "2.50 M" and nat.format_big(1500) == "1.5 k" and nat.format_big(42) == "42",
		"format_big formats M/k/unit")

	var ema := {"Main": 2.0, "Old": 1.0}
	var res: Dictionary = nat.proc_end_frame({"Main": 4000, "World": 3000}, ema, 5.0, true, 0.0, 1.0, 0, 2000000)
	check(bool(res.get("has_sample", false)) and is_equal_approx(float(res.get("total_ms", 0.0)), lerpf(5.0, 7.0, 0.15)),
		"proc_end_frame computes total EMA")
	check(is_equal_approx(float(ema.get("Old", 0.0)), 0.85) and is_equal_approx(float(ema.get("World", 0.0)), 3.0),
		"proc_end_frame updates and decays ema in place")
	check(is_equal_approx(float(res.get("peak_ms", 0.0)), 7.0), "proc_end_frame rotates 1s peak")
	check(nat.top_scripts_line({"a": 0.1, "b": 2.5, "c": 0.02}) == "Top scripts (ms): b 2.5 | a 0.1",
		"top_scripts_line filters and sorts")

	check(RenderStats.stage_of("Render Opaque Pass") == "opaque" and RenderStats.stage_of("FSR2") == "post",
		"RenderStats.stage_of delegates to native")
	var folded: Array = nat.fold_render_steps([{"vp_1234_a": 1.25, "vp_1234_b": 0.75}, {"vp_1234_a": 0.5}])
	check(folded.size() == 2 and is_equal_approx(float((folded[0] as Dictionary).get("vp_1234", 0.0)), 2.0),
		"fold_render_steps folds viewport slices")


func _test_stutter_and_soak(nat: RefCounted) -> void:
	check(StutterProbe._digitless("Assembler_12@34-mk2") == "Assemblermk", "digitless strips digits/symbols")
	var f0 := [12.0, 1.0, 0.5, 0.2, 0.1, 0.3, 2.0, 4.0, 0, 0.0, 0.0, 100, 3.0, 0.2, {"World": 1.5}, 0, 100, 5000, {"nodes": 10, "ms_fx": 0.5}, {"w_build": 1.2, "q_free": 2}]
	var f1 := [40.0, 5.0, 2.0, 3.0, 1.0, 2.0, 6.0, 9.0, 0, 0.0, 0.0, 101, 12.0, 0.5, {"World": 18.0, "Bridge": 4.0}, 1, 250, 12000, {"nodes": 14, "ms_fx": 1.5}, {"w_build": 8.4, "q_free": 1}]
	var frames := [f0, f1]
	var sum: Dictionary = StutterProbe.summarize(frames)
	check(int(sum.get("frames", 0)) == 2 and int(sum.get("over16", 0)) == 1 and int(sum.get("over33", 0)) == 1
		and is_equal_approx(float(sum.get("worst", 0.0)), 40.0)
		and is_equal_approx(float((sum.get("segments_in_frames_over_33", {}) as Dictionary).get("World", 0.0)), 18.0),
		"StutterProbe.summarize aggregates frames and slow segments")
	var wins: PackedStringArray = nat.format_windows(frames)
	var secs: PackedStringArray = nat.format_seconds(frames)
	check(wins.size() == 1 and wins[0].begins_with("WINDOW   2 frames") and secs.size() == 1 and secs[0].begins_with("AFTER SHOT second  1"),
		"format_windows and format_seconds format output lines")
	var segs: Dictionary = nat.segments_from_marks([[1000, "A"], [3500, "B"]], 500, 0.1, false)
	check(is_equal_approx(float(segs.get("before", 0.0)), 0.5) and is_equal_approx(float(segs.get("B", 0.0)), 2.5),
		"segments_from_marks assigns before and subsequent labels")
	var pose: Dictionary = nat.fly_step_pose(StutterProbe.FLY_CLIMB, 0.5, 0.016, 64.0, Vector3(0, 40, 0), Vector3(0, 40, 0), Vector3.ZERO, 0.0, 0.0)
	check(is_equal_approx((pose.get("eye", Vector3.ZERO) as Vector3).y, 170.0), "fly_step_pose interpolates climb height")

	# SoakProbe native accumulator
	nat.soak_reset()
	nat.soak_push_frame(10.0, 2.0)
	nat.soak_push_frame(20.0, 4.0)
	nat.soak_push_frame(40.0, 8.0)
	nat.soak_push_frame(NAN, INF)
	var s1: Dictionary = nat.soak_build_sample({"t": 10.0, "static_mb": 100.0, "video_mb": 50.0, "objects": 10, "nodes": 5, "orphans": 0, "gaps": 0, "resyncs": 0, "full_resyncs": 0, "ups": 60.0})
	check(int(s1.get("frames", 0)) == 4 and int(s1.get("over16", 0)) == 2 and int(s1.get("over33", 0)) == 1
		and is_equal_approx(float(s1.get("worst", 0.0)), 40.0),
		"soak_build_sample computes frame stats and clears buffers")
	var s2: Dictionary = nat.soak_build_sample({"t": 20.0, "static_mb": 101.0, "video_mb": 51.0, "objects": 11, "nodes": 6, "orphans": 0, "gaps": 0, "resyncs": 0, "full_resyncs": 0, "ups": 59.5})
	check(int(s2.get("frames", 0)) == 0, "soak_build_sample buffer cleared between samples (shared-array check)")
	var soak_sum: Dictionary = nat.soak_summarize([s1, s2], 120.0, 2, 2, 1, 10.0)
	check(is_equal_approx(float(soak_sum.get("minutes", 0.0)), 2.0) and is_equal_approx(float(soak_sum.get("ups_min", 0.0)), 59.5),
		"soak_summarize computes minutes and ups_min")


func _test_lod_update_and_debug_menu(nat: RefCounted) -> void:
	check(is_equal_approx(float(nat.lod_chunk_allowed(Vector2i(1, 0), Vector3(0.0, 0.0, 0.0), 0.1, -1.0, 32, 0.0)), 3.2),
		"lod_chunk_allowed computes distance * per_tile")
	var collected: Array = nat.lod_collect_chunks([Vector2i(5, 5), Vector2i(1, 0), Vector2i(0, 0)], Vector2i.ZERO, Vector2i.ZERO, 1)
	check(collected == [Vector2i(0, 0), Vector2i(1, 0)], "lod_collect_chunks filters and sorts by distance")
	var mesh := BoxMesh.new()
	check(nat.lod_key_label([mesh, 2], {mesh: "box"}) == "box[2]", "lod_key_label formats compound key")
	var anomalies: PackedStringArray = nat.lod_node_anomalies(false, false, false, false, true, 0.5, false, false, true, false, false, false, false, true, false)
	check(Array(anomalies) == ["HIDDEN", "FADE_LOW", "ZERO_INST"], "lod_node_anomalies tags match expected")
	check(nat.lod_format_protos({"b": 2, "a": 5}) == "  PROTOS: a=5 b=2", "lod_format_protos sorts alphabetically")

	# UpdateOverlay
	check(UpdateOverlay.guess_dir(Vector2i(2, 1), Vector2(20.5, 5.0)) == 4
		and UpdateOverlay.guess_dir(Vector2i(2, 1), Vector2(20.0, 4.5)) == 0,
		"UpdateOverlay.guess_dir matches odd/even tile logic")
	var g: Array = UpdateOverlay.geo_of_meta(PackedInt32Array([1, 256, 8, 256, 0, 512, 0, 768, 0]))
	check(UpdateOverlay.lane_point(g, 128).is_equal_approx(Vector2(2.0, 0.0)), "UpdateOverlay.lane_point midpoint")
	var still_out: PackedFloat32Array = nat.update_append_still(PackedFloat32Array(), Vector2(1.0, 2.0), Vector2(3.0, 4.0), 0.0, 0.0, Color.WHITE, -1.0)
	var still_buf: PackedFloat32Array = nat.update_build_still_buffer(still_out, 0.06)
	check(still_out.size() == 11 and still_buf.size() == 20 and is_equal_approx(still_buf[7], 0.06),
		"update_build_still_buffer packs 20 floats with LIFT")
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.instance_count = 4
	var drained: Dictionary = nat.update_drain_layer(mm, PackedFloat32Array([1.0, 2.0, 1.0, 1.0, 0.0, 0.1]), PackedFloat32Array(), 0, 0, 5.0, 0.06, 4, 512)
	check(int(drained.get("used", 0)) == 1 and int(drained.get("next", 0)) == 1
		and (drained.get("queue", PackedFloat32Array()) as PackedFloat32Array).is_empty(),
		"update_drain_layer drains queue and updates MultiMesh")

	# DebugMenu
	check(DebugMenu.clock_text(0.0) == "12:00" and DebugMenu.clock_text(0.5) == "00:00", "DebugMenu.clock_text noon/midnight")
	check(is_equal_approx(DebugMenu.slider_of(0.25), 0.75) and is_equal_approx(DebugMenu.daytime_of(0.75), 0.25),
		"DebugMenu.slider_of / daytime_of invert")
	var tp_bad: Dictionary = nat.parse_teleport_coords("nan", "0")
	var tp_ok: Dictionary = nat.parse_teleport_coords("12.5", "-3.5")
	check(not bool(tp_bad.get("ok", false)) and bool(tp_ok.get("ok", false)) and str(tp_ok.get("cmd", "")) == "/f3d-debug teleport 12.5 -3.5",
		"parse_teleport_coords validates finite bounds and formats command")
	var rpt := {"name": "Stand", "seconds": 10.0, "when": "t0", "p50": 11.0, "primitives_p50": 2100000, "previous": {"p50": 10.0}}
	var rpt_txt: String = DebugMenu.report_text(rpt)
	check(rpt_txt.contains("+10.0%") and rpt_txt.contains("2.10 M"), "DebugMenu.report_text formats delta and M-units")


func _initialize() -> void:
	TestEnv.isolate("debug_probes_native_test")
	NativeLibrary.ensure()
	StutterProbe = load("res://scripts/debug/stutter_probe.gd")
	SoakProbe = load("res://scripts/debug/soak_probe.gd")
	UpdateOverlay = load("res://scripts/debug/update_overlay.gd")
	DebugMenu = load("res://scripts/ui/factorio/debug_menu.gd")
	_run.call_deferred()


func _run() -> void:
	check(ClassDB.class_exists(&"DebugProbesNative"), "DebugProbesNative registered in ClassDB")
	var nat: RefCounted = RenderStats.new_probes_native()
	check(nat != null, "RenderStats.new_probes_native() instantiates DebugProbesNative")
	if nat != null:
		_test_ring_histogram_and_pct(nat)
		_test_debug_overlay_and_render_stats(nat)
		_test_stutter_and_soak(nat)
		_test_lod_update_and_debug_menu(nat)
	print("debug_probes_native_test: %d failures" % fails)
	quit(1 if fails > 0 else 0)
