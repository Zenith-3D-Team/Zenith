extends SceneTree
## Native unit, parity, and benchmark tests for expanded HighlightNative (pipeline_marks.gd)
## and BlueprintPreviewNative (blueprint_preview.gd, drag_build.gd, rail_blocks.gd).
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/bp_pipeline_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")

var PipelineMarks: Script
var BlueprintPreview: Script
var DragBuild: Script
var RailBlocks: Script
var RailPlanner: Script
var WorldMirror: Script
var ChunkView: Script

var fails := 0


func _check(ok: bool, what: String) -> void:
	if ok:
		print("PASS ", what)
	else:
		fails += 1
		print("FAIL ", what)


func _initialize() -> void:
	TestEnv.isolate("bp_pipeline_native_test")
	_run.call_deferred()


func _run() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"HighlightNative") or not ClassDB.class_exists(&"BlueprintPreviewNative"):
		print("bp_pipeline_native_test: native classes not loaded, skipped")
		TestEnv.clean()
		quit(0)
		return

	PipelineMarks = load("res://scripts/player/pipeline_marks.gd")
	BlueprintPreview = load("res://scripts/player/blueprint_preview.gd")
	DragBuild = load("res://scripts/player/drag_build.gd")
	RailBlocks = load("res://scripts/player/rail_blocks.gd")
	RailPlanner = load("res://scripts/player/rail_planner.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ChunkView = load("res://scripts/world/chunk_view.gd")

	_test_pipeline_native()
	_test_blueprint_preview_native()
	_test_drag_build_native()
	_test_rail_blocks_native()

	print("BP PIPELINE NATIVE FAILS: ", fails)
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


func _test_pipeline_native() -> void:
	var hl: Object = ClassDB.instantiate(&"HighlightNative")
	var quads: Array = hl.call("build_pipeline_quads", PackedVector2Array([
		Vector2(1.5, 2.5), Vector2(1.0, 0.0),
		Vector2(3.5, 2.5), Vector2(0.0, -1.0),
	]), 0.5, 0.05)
	_check(quads.size() == 3 and (quads[0] as PackedVector3Array).size() == 8
		and (quads[1] as PackedVector2Array).size() == 8 and (quads[2] as PackedInt32Array).size() == 12
		and is_equal_approx((quads[0] as PackedVector3Array)[0].y, 0.05),
		"HighlightNative.build_pipeline_quads: 2 quads -> 8 verts, 8 UVs, 12 indices at y=0.05")

	var w: Object = WorldMirror.new()
	w.pick_build_usec = 1 << 40
	w.protos.add_entities([
		[61, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[62, "pipe-to-ground", "pipe-to-ground", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[63, "storage-tank", "storage-tank", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
		[64, "pump", "pump", -0.5, -1.0, 0.5, 1.0, 120, 120, 120, 1, 2],
	])
	var eprops := {
		62: {"under": 10.0},
		63: {"x": {"fj": [[1, -1, 0, "b"], [1, 1, 4, "b"], [-1, 1, 8, "b"], [-1, -1, 12, "b"]]}},
	}
	for c in range(0, 4200 / 32 + 1):
		w.chunks[Vector2i(c, 0)] = ChunkView.new()
	var t := func(x: float) -> int: return int(x * 256.0)
	# Small connected pipeline: pipes -> underground pair -> pipe -> tank -> pump (stops) -> pipe
	w._add([100, 61, t.call(0.5), t.call(0.5), 0])
	w._add([101, 62, t.call(1.5), t.call(0.5), 12])
	w._add([102, 62, t.call(6.5), t.call(0.5), 4])
	w._add([103, 61, t.call(7.5), t.call(0.5), 0])
	w._add([104, 63, t.call(9.5), t.call(1.5), 0])
	w._add([105, 64, t.call(12.0), t.call(2.5), 4])
	w._add([106, 61, t.call(13.5), t.call(2.5), 0])
	# A flipped tank with a pipe at each corner of its west side: its connections are mirrored, so the southern one joins.
	w._add([110, 63, t.call(23.5), t.call(1.5), 0, {"mi": 1}])
	w._add([111, 61, t.call(21.5), t.call(0.5), 0])
	w._add([112, 61, t.call(21.5), t.call(2.5), 0])
	var f_small: RefCounted = PipelineMarks.segment_from(w, w.entities.get(100), eprops)
	var u_small: Array = f_small.units.keys()
	u_small.sort()
	_check(u_small == [100, 101, 102, 103, 104] and f_small.unders.size() == 1
		and f_small.joints.size() == 3 and (f_small.uv3 as PackedVector3Array).size() == 16,
		"PipelineMarks BFS: pipe + underground pair (4 dash quads) + tank stops at pump (%s)" % [u_small])

	var mirrored: Array = [110, 111, 112].map(func(unit: int) -> Array:
		var joined: Array = PipelineMarks.segment_from(w, w.entities.get(unit), eprops).units.keys()
		joined.sort()
		return joined)
	_check(mirrored == [[110, 112], [111], [110, 112]], "PipelineMarks BFS: a flipped tank joins at its mirrored connections (%s)" % [mirrored])
	var west: Array = PipelineMarks.tank_ports(w, eprops, w.entities.get(110)).filter(func(port: Array) -> bool: return port[1].x < 22)
	_check(west == [[Vector2i(22, 2), Vector2i(21, 2)]], "PipelineMarks.tank_ports: and says so (%s)" % [west])

	var was_joints: bool = PipelineMarks.show_pipe_joints
	PipelineMarks.show_pipe_joints = true
	var f_j: RefCounted = PipelineMarks.segment_from(w, w.entities.get(100), eprops)
	_check((f_j.jv as PackedVector3Array).size() == 12 and (f_j.ji as PackedInt32Array).size() == 18,
		"PipelineMarks quads: show_pipe_joints=true emits 3 joint quads (12 verts)")
	PipelineMarks.show_pipe_joints = was_joints

	# The window's "Visualize pipeline" box: its entity's pipeline shows with nothing hovered or held.
	var boxed: Node3D = PipelineMarks.new()
	boxed.world = w
	var box_asks := func() -> int: return 100
	boxed.asked = box_asks
	for i in 8:
		boxed.update(null, null, false, null, eprops, {}, [])
	_check(boxed.shown.size() == 1, "PipelineMarks: the window's box shows its pipeline (%d)" % boxed.shown.size())
	boxed.asked = Callable()
	boxed.update(null, null, false, null, eprops, {}, [])
	_check(boxed.shown.is_empty(), "PipelineMarks: unticked or closed, it goes")
	boxed.free()

	# Benchmark: 4,000-node pipeline BFS + quad mesh
	var w_big: Object = WorldMirror.new()
	w_big.pick_build_usec = 1 << 40
	w_big.protos.add_entities([[61, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1]])
	for c in range(0, 4200 / 32 + 1):
		w_big.chunks[Vector2i(c, 0)] = ChunkView.new()
	for i in 4200:
		w_big._add([1000 + i, 61, t.call(i + 0.5), t.call(0.5), 0])
	var t0 := Time.get_ticks_usec()
	var f_big: RefCounted = PipelineMarks.segment_from(w_big, w_big.entities.get(1000), {})
	var us_big := Time.get_ticks_usec() - t0
	_check(f_big.nodes.size() == 4000 and f_big.capped and not f_big.chunks.is_empty(),
		"PipelineMarks bench: 4,000-node BFS completed in %.2f ms (capped=%s)" % [us_big / 1000.0, f_big.capped])

	# Strict deadline test (--highlight-spike-cap): yields immediately after rebuilding a chunk when over deadline,
	# rather than scanning all 32 steps / multiple dense chunks without checking deadline, while preserving exact parity.
	var w_dense: Object = WorldMirror.new()
	w_dense.pick_build_usec = 1 << 40
	w_dense.protos.add_entities([
		[61, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[70, "transport-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 200, 180, 0, 1, 1],
	])
	for cx in range(0, 6):
		w_dense.chunks[Vector2i(cx, 0)] = ChunkView.new()
	var uid_d := 5000
	# 6 chunks * 32 pipes + 150 decoy belts per chunk
	for cx in range(0, 6):
		for b in 150:
			uid_d += 1
			w_dense._add([uid_d, 70, t.call(cx * 32 + (b % 32) + 0.5), t.call(2 + (b / 32) + 0.5), 0])
	var root_uid := uid_d + 1
	for i in 160:
		uid_d += 1
		w_dense._add([uid_d, 61, t.call(i + 0.5), t.call(0.5), 0])
	var ref_dense: RefCounted = PipelineMarks.segment_from(w_dense, w_dense.entities.get(root_uid), {})
	var hl_s: Object = ClassDB.instantiate(&"HighlightNative")
	var jid_s := int(hl_s.call("pipeline_begin", w_dense, {}, w_dense.entities.get(root_uid), 4000, false, false))
	var past_deadline := Time.get_ticks_usec() - 1
	var first_step: Dictionary = hl_s.call("pipeline_step_capped", jid_s, null, null, past_deadline, 1024, true)
	var first_nodes: Array = first_step.get("new_nodes", [])
	_check(not bool(first_step.get("finished", true)) and first_nodes.size() <= 8,
		"HighlightNative.pipeline_step_capped: strict deadline yields immediately after chunk scan (%d nodes)" % first_nodes.size())
	var total_nodes := first_nodes.size()
	var res_guard := 0
	var done_s := bool(first_step.get("finished", false))
	while not done_s and res_guard < 500:
		var st_r: Dictionary = hl_s.call("pipeline_step_capped", jid_s, null, null, Time.get_ticks_usec() + 5000, 1024, true)
		total_nodes += (st_r.get("new_nodes", []) as Array).size()
		done_s = bool(st_r.get("finished", false))
		res_guard += 1
	hl_s.call("pipeline_drop", jid_s)
	_check(done_s and total_nodes == ref_dense.nodes.size(),
		"HighlightNative.pipeline_step_capped: resumed strict BFS matches segment_from (%d == %d)" % [total_nodes, ref_dense.nodes.size()])

	# Legacy non-strict mode (strict_deadline=false): does not yield before step 32 even when deadline is in the past
	var jid_leg := int(hl_s.call("pipeline_begin", w_dense, {}, w_dense.entities.get(root_uid), 4000, false, false))
	var leg_step: Dictionary = hl_s.call("pipeline_step_capped", jid_leg, null, null, Time.get_ticks_usec() - 1, 1024, false)
	var leg_nodes: Array = leg_step.get("new_nodes", [])
	hl_s.call("pipeline_drop", jid_leg)
	_check(not bool(leg_step.get("finished", true)) and leg_nodes.size() == 32,
		"HighlightNative.pipeline_step_capped(strict=false): matches legacy 32-step floor (%d nodes)" % leg_nodes.size())

	# Repeated past-deadline slices across complex graph (pipes + underground reach + storage-tank + T-branch + loop)
	var w_cx: Object = WorldMirror.new()
	w_cx.pick_build_usec = 1 << 40
	w_cx.protos.add_entities([
		[61, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[62, "pipe-to-ground", "pipe-to-ground", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[63, "storage-tank", "storage-tank", -1.5, -1.5, 1.5, 1.5, 120, 120, 120, 3, 3],
	])
	var eprops_cx := {
		62: {"under": 6.0},
		63: {"x": {"fj": [[1, -1, 0, "b"], [1, 1, 4, "b"], [-1, 1, 8, "b"], [-1, -1, 12, "b"]]}},
	}
	for cx in range(0, 3):
		w_cx.chunks[Vector2i(cx, 0)] = ChunkView.new()
	var u_cx := 8000
	# Pipes across x=0..30 with a 2x2 loop at x=10..11, y=0..1 and a T-branch at x=20, y=1..4
	var cx_root := u_cx + 1
	for i in 31:
		u_cx += 1
		w_cx._add([u_cx, 61, t.call(float(i) + 0.5), t.call(0.5), 0])
	# Loop bottom
	for i in [10, 11]:
		u_cx += 1
		w_cx._add([u_cx, 61, t.call(float(i) + 0.5), t.call(1.5), 0])
	# T-branch south
	for iy in range(1, 5):
		u_cx += 1
		w_cx._add([u_cx, 61, t.call(20.5), t.call(float(iy) + 0.5), 0])
	# Underground pair crossing chunk 0->1 border (x=31 dir=12 west-open -> east underground -> x=36 dir=4 east-open, dist=5 <= under 6)
	u_cx += 1
	w_cx._add([u_cx, 62, t.call(31.5), t.call(0.5), 12])
	u_cx += 1
	w_cx._add([u_cx, 62, t.call(36.5), t.call(0.5), 4])
	# Pipe + storage tank in chunk 1 + continuing pipes into chunk 2
	u_cx += 1
	w_cx._add([u_cx, 61, t.call(37.5), t.call(0.5), 0])
	u_cx += 1
	w_cx._add([u_cx, 63, t.call(39.5), t.call(1.5), 0])
	for i in range(41, 70):
		u_cx += 1
		w_cx._add([u_cx, 61, t.call(float(i) + 0.5), t.call(2.5), 0])
	var ref_cx: RefCounted = PipelineMarks.segment_from(w_cx, w_cx.entities.get(cx_root), eprops_cx)
	var ref_cx_units: Array = ref_cx.units.keys()
	ref_cx_units.sort()
	var hl_cx: Object = ClassDB.instantiate(&"HighlightNative")
	var jid_cx := int(hl_cx.call("pipeline_begin", w_cx, eprops_cx, w_cx.entities.get(cx_root), 4000, true, true))
	var got_cx_units: Array = []
	var max_slice_n := 0
	var slices_cx := 0
	var done_cx := false
	var last_cx_res := {}
	while not done_cx and slices_cx < 400:
		last_cx_res = hl_cx.call("pipeline_step_capped", jid_cx, null, null, Time.get_ticks_usec() - 1, 1024, true)
		var sn: Array = last_cx_res.get("new_nodes", [])
		max_slice_n = maxi(max_slice_n, sn.size())
		var su: PackedInt64Array = last_cx_res.get("new_units", PackedInt64Array())
		for uid_v: int in su:
			got_cx_units.append(uid_v)
		done_cx = bool(last_cx_res.get("finished", false))
		slices_cx += 1
	hl_cx.call("pipeline_drop", jid_cx)
	got_cx_units.sort()
	var cx_unders: Array = last_cx_res.get("unders", [])
	var cx_joints: Array = last_cx_res.get("joints", [])
	_check(done_cx and max_slice_n <= 8 and got_cx_units == ref_cx_units
		and cx_unders.size() == ref_cx.unders.size() and cx_joints.size() == ref_cx.joints.size(),
		"HighlightNative.pipeline_step_capped: every-slice past deadline preserves pipes/undergrounds/tanks/branches (%d==%d units, max_slice=%d, slices=%d)"
		% [got_cx_units.size(), ref_cx_units.size(), max_slice_n, slices_cx])
	for cv_cx in w_cx.chunks.values():
		(cv_cx as Object).free()
	w_cx.free()

	# PipelineMarks async core texture load (_picture_immediate, _request_picture, _poll_pictures) + WeakRef pruning + rollback
	var FluidsPowerLayer: Script = load("res://scripts/world/fluids_power.gd")
	var GroundHeight: Script = load("res://scripts/world/ground_height.gd")
	var CursorOverlay: Script = load("res://scripts/player/cursor_overlay.gd")
	var test_miss_path := "__pipeline_test_missing_tex__/nope.png"
	var test_hit_path := "__pipeline_test_cached_tex__/hit.png"
	PipelineMarks._pictures.erase(test_miss_path)
	PipelineMarks._pictures.erase(test_hit_path)
	FluidsPowerLayer._core_textures.erase(test_miss_path)
	FluidsPowerLayer._core_textures.erase(test_hit_path)
	# 1. Pre-populated core cache hits immediately without spawning a worker job
	var hit_img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	hit_img.fill(Color.CYAN)
	var hit_tex := ImageTexture.create_from_image(hit_img)
	FluidsPowerLayer._core_textures[test_hit_path] = hit_tex
	var imm_hit: Texture2D = PipelineMarks._picture_immediate(test_hit_path, "joint")
	_check(imm_hit == hit_tex and PipelineMarks._pictures.get(test_hit_path) == hit_tex and not PipelineMarks._pic_jobs.has(test_hit_path),
		"PipelineMarks._picture_immediate: core texture cache hit returns texture immediately without worker job")
	# 2. Cache miss returns fallback immediately, requests async load, updates live material, prunes freed WeakRef safely
	var imm_miss: Texture2D = PipelineMarks._picture_immediate(test_miss_path, "under")
	var live_mat: ShaderMaterial = GroundHeight.overlay_material(9, imm_miss)
	var dead_mat: ShaderMaterial = GroundHeight.overlay_material(9, imm_miss)
	PipelineMarks._request_picture(test_miss_path, "under", dead_mat)
	PipelineMarks._request_picture(test_miss_path, "under", live_mat)
	dead_mat = null  # drop strong reference so WeakRef expires before _poll_pictures runs
	var wait_p := 0
	while PipelineMarks._pic_jobs.has(test_miss_path) and wait_p < 250:
		OS.delay_msec(2)
		PipelineMarks._poll_pictures()
		wait_p += 1
	PipelineMarks._poll_pictures()
	var after_tex: Variant = live_mat.get_shader_parameter(&"picture")
	var waiting_clean: bool = not PipelineMarks._pic_waiting.any(func(e: Array) -> bool: return str(e[1]) == test_miss_path)
	_check(imm_miss != null and not PipelineMarks._pic_jobs.has(test_miss_path)
		and PipelineMarks._pictures.has(test_miss_path) and after_tex == PipelineMarks._pictures[test_miss_path]
		and waiting_clean,
		"PipelineMarks async texture: miss resolves to fallback cleanly, updates live material, prunes dead WeakRef")
	# 2b. Real core PNG async load (when Factorio data dir is available): worker loads ImageTexture and swaps it onto material
	var ItemIcons: Script = load("res://scripts/world/item_icons.gd")
	var fdir := str(ItemIcons.factorio_data_dir())
	var real_rel := str(PipelineMarks.UNDER_PICTURE)
	if fdir != "" and FileAccess.file_exists(fdir.path_join(real_rel)):
		var had_pm_real: bool = PipelineMarks._pictures.has(real_rel)
		var prev_pm_real: Variant = PipelineMarks._pictures.get(real_rel)
		var had_fp_real: bool = FluidsPowerLayer._core_textures.has(real_rel)
		var prev_fp_real: Variant = FluidsPowerLayer._core_textures.get(real_rel)
		PipelineMarks._pictures.erase(real_rel)
		FluidsPowerLayer._core_textures.erase(real_rel)
		var fallback_tex: Texture2D = PipelineMarks._picture_immediate(real_rel, "under")
		var real_mat: ShaderMaterial = GroundHeight.overlay_material(9, fallback_tex)
		PipelineMarks._request_picture(real_rel, "under", real_mat)
		var wait_r := 0
		while PipelineMarks._pic_jobs.has(real_rel) and wait_r < 250:
			OS.delay_msec(2)
			PipelineMarks._poll_pictures()
			wait_r += 1
		PipelineMarks._poll_pictures()
		var loaded_real: Variant = real_mat.get_shader_parameter(&"picture")
		_check(loaded_real is ImageTexture and loaded_real != fallback_tex and PipelineMarks._pictures.get(real_rel) == loaded_real,
			"PipelineMarks async texture: real core PNG loaded off-thread and swapped onto live ShaderMaterial")
		if had_pm_real:
			PipelineMarks._pictures[real_rel] = prev_pm_real
		if had_fp_real:
			FluidsPowerLayer._core_textures[real_rel] = prev_fp_real
	# 3. Rollback (--highlight-spike-cap=off): synchronous legacy picture() + _forget() clean
	var was_sc_p: bool = CursorOverlay.spike_cap
	CursorOverlay.spike_cap = false
	var leg_path := "__pipeline_test_legacy_tex__/leg.png"
	PipelineMarks._pictures.erase(leg_path)
	FluidsPowerLayer._core_textures.erase(leg_path)
	var leg_tex: Texture2D = PipelineMarks.picture(leg_path, "joint")
	_check(leg_tex != null and PipelineMarks._pictures.get(leg_path) == leg_tex and not PipelineMarks._pic_jobs.has(leg_path),
		"PipelineMarks (--highlight-spike-cap=off): legacy synchronous picture() works without async jobs")
	CursorOverlay.spike_cap = was_sc_p
	PipelineMarks._pictures.erase(test_miss_path)
	PipelineMarks._pictures.erase(test_hit_path)
	PipelineMarks._pictures.erase(leg_path)
	FluidsPowerLayer._core_textures.erase(test_miss_path)
	FluidsPowerLayer._core_textures.erase(test_hit_path)
	FluidsPowerLayer._core_textures.erase(leg_path)

	# 4. Zero-budget FrameBudget exhaustion: small pipeline commits immediately and 4,000-pipe pipeline finishes within 200 calls.
	var FrameBudget: Script = load("res://scripts/world/frame_budget.gd")
	var was_sc_z: bool = CursorOverlay.spike_cap
	CursorOverlay.spike_cap = true
	FrameBudget.spent(&"messages", 50000, 0)
	for _fg in 16:
		if int(FrameBudget.grant(&"pipelines")) == 0:
			break
	var zero_grant: int = int(FrameBudget.grant(&"pipelines"))
	var vis_z: Node = PipelineMarks.new()
	vis_z.world = w
	vis_z.update(w.entities.get(100), null, false, null, eprops, {}, [])
	var small_immediate: bool = vis_z.shown.size() == 1 and vis_z._job == null
	vis_z.free()
	var vis_zb: Node = PipelineMarks.new()
	vis_zb.world = w_big
	var zb_calls := 0
	var zb_max_us := 0
	while vis_zb.shown.is_empty() and zb_calls < 200:
		vis_zb.update(w_big.entities.get(1000), null, false, null, {}, {}, [])
		zb_max_us = maxi(zb_max_us, int(vis_zb.last_usec))
		zb_calls += 1
	var big_finished: bool = vis_zb.shown.size() == 1 and vis_zb.shown[0].flood.units.size() == PipelineMarks.CAP
	vis_zb.free()
	CursorOverlay.spike_cap = was_sc_z
	_check(zero_grant == 0 and small_immediate and big_finished and zb_calls < 200,
		"PipelineMarks zero-budget floor: small immediate (%s) and 4,000-pipe completes in %d calls (grant=%d, max=%d us)"
		% [small_immediate, zb_calls, zero_grant, zb_max_us])

	for cv_item in w_dense.chunks.values():
		(cv_item as Object).free()
	w_dense.free()
	for cv_item in w.chunks.values():
		(cv_item as Object).free()
	w.free()
	for cv_item in w_big.chunks.values():
		(cv_item as Object).free()
	w_big.free()


func _test_blueprint_preview_native() -> void:
	var nat: Object = ClassDB.instantiate(&"BlueprintPreviewNative")
	var w: Object = WorldMirror.new()
	w.pick_build_usec = 1 << 40
	w.protos.add_entities([
		[1, "transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 200, 180, 0, 1, 1],
		[2, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 120, 1, 1],
		[3, "stone-wall", "wall", -0.5, -0.5, 0.5, 0.5, 200, 200, 200, 1, 1],
		[4, "gun-turret", "ammo-turret", -1.0, -1.0, 1.0, 1.0, 200, 100, 100, 2, 2],
		[5, "tree-01", "tree", -0.4, -0.4, 0.4, 0.4, 40, 110, 40, 1, 1],
		[6, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 150, 110, 60, 1, 1],
		[7, "iron-chest", "container", -0.35, -0.35, 0.35, 0.35, 120, 120, 120, 1, 1],
	])
	w.protos.add_tiles([[1, "grass-1", 60, 90, 30], [2, "water", 50, 80, 120], [3, "empty-space", 0, 0, 0]])
	var cv: Object = ChunkView.new()
	cv.tile_ids.resize(32 * 32)
	cv.tile_ids.fill(1)
	cv.tile_ids[3 * 32 + 5] = 2  # water at (5, 3)
	cv.tile_ids[4 * 32 + 5] = 3  # void at (5, 4)
	w.chunks[Vector2i.ZERO] = cv

	# Layout + joins: curved belt, 2x2 wall block (with diagonal bit 16), 2 pipes, turret.
	var entries := [
		{"p": 1, "at": Vector2(0.5, 1.5), "d": 4},   # belt feeding south-turn belt from west (left)
		{"p": 1, "at": Vector2(1.5, 1.5), "d": 8},   # belt facing south, fed from west (right in its frame -> "r")
		{"p": 2, "at": Vector2(4.5, 0.5), "d": 0},
		{"p": 2, "at": Vector2(5.5, 0.5), "d": 0},
		{"p": 3, "at": Vector2(0.5, 4.5), "d": 0},
		{"p": 3, "at": Vector2(1.5, 4.5), "d": 0},
		{"p": 3, "at": Vector2(0.5, 5.5), "d": 0},
		{"p": 3, "at": Vector2(1.5, 5.5), "d": 0},
		{"p": 4, "at": Vector2(8.0, 8.0), "d": 0},
	]
	nat.call("bp_begin", entries, [Vector2(0, 0), Vector2(1, 0)], 0, false, w.protos)
	var pr: Dictionary = nat.call("bp_step_place", 0, 64)
	var er: Dictionary = nat.call("bp_step_extra", 0, 64, {})
	var rows: Array = nat.call("bp_get_build_slice", 0, 64)
	_check(bool(pr["done"]) and bool(er["done"]) and rows.size() == 9
		and str((rows[1][4] as Dictionary).get("s", "")) == "r"
		and int((rows[2][4] as Dictionary).get("pc", 0)) == 2
		and int((rows[4][4] as Dictionary).get("wc", 0)) == 22
		and (pr["turret_spots"] as Array).size() == 1,
		"BlueprintPreviewNative layout & joins: belt curve=%s pipe_pc=%s wall_wc=%s turrets=%d" % [
			rows[1][4], rows[2][4], rows[4][4], (pr["turret_spots"] as Array).size()])

	# Mirror + rotate
	nat.call("bp_begin", [{"p": 1, "at": Vector2(2.0, -0.5), "d": 4}], [Vector2(1, 2)], 1, true, w.protos)
	nat.call("bp_step_place", 0, 64)
	nat.call("bp_step_extra", 0, 64, {})
	var mrows: Array = nat.call("bp_get_build_slice", 0, 64)
	var tbuf: PackedFloat32Array = nat.call("bp_tile_transforms_packed", [Vector2(1, 2)], 1, true)
	# (1.5, 2.5) mirrored -> (-1.5, 2.5), rotated 1 cw -> (-2.5, -1.5)
	_check((mrows[0][1] as Vector2).is_equal_approx(Vector2(0.5, -2.0)) and int(mrows[0][2]) == 0
		and tbuf.size() == 16 and is_equal_approx(tbuf[3], -2.5) and is_equal_approx(tbuf[11], -1.5),
		"BlueprintPreviewNative mirror+turn: entity at %s dir=%d, tile at (%.1f, %.1f)" % [mrows[0][1], mrows[0][2], tbuf[3], tbuf[11]])

	# Overlap / collision checks
	w._add([200, 5, int(1.5 * 256), int(1.5 * 256), 0])  # tree at (1, 1)
	w._add([201, 6, int(2.5 * 256), int(1.5 * 256), 0])  # wooden-chest at (2, 1)
	var items := [
		[w.protos.entity(1), Vector2(1.5, 1.5), Vector2i(1, 1)],  # over tree
		[w.protos.entity(7), Vector2(2.5, 1.5), Vector2i(1, 1)],  # iron-chest over wooden-chest (fast-replace)
		[w.protos.entity(1), Vector2(5.5, 4.5), Vector2i(1, 1)],  # over void
	]
	var rg := {"container": "container"}
	nat.call("bp_set_check_items", items, w.protos, rg, Callable())
	var chk0: Dictionary = nat.call("bp_check_step", w, Vector2.ZERO, 0, 0, 3, 1 << 62, Callable(), Callable())
	var ch0: PackedInt32Array = chk0["changes"]
	nat.call("bp_reset_check")
	var chk1: Dictionary = nat.call("bp_check_step", w, Vector2.ZERO, 1, 0, 3, 1 << 62, Callable(), Callable())
	var ch1: PackedInt32Array = chk1["changes"]
	_check(ch0 == PackedInt32Array([0, 1, 2, 1]) and ch1 == PackedInt32Array([0, 0]),
		"BlueprintPreviewNative collision: mode 0 blocks tree & void (%s), mode 1 clears tree (%s)" % [ch0, ch1])

	# Benchmark: 4,000-entity blueprint layout + MultiMesh pack + collision check
	var big_entries: Array = []
	var big_items: Array = []
	var big_xfs: Array = []
	for y in 50:
		for x in 80:
			var pid := 1 if y % 3 == 0 else (2 if y % 3 == 1 else 3)
			var at := Vector2(x + 0.5, y + 0.5)
			big_entries.append({"p": pid, "at": at, "d": 4 if pid == 1 else 0})
			big_items.append([w.protos.entity(pid), at, Vector2i(1, 1)])
			big_xfs.append(Transform3D(Basis.IDENTITY, Vector3(at.x, 0.0, at.y)))
	var t0 := Time.get_ticks_usec()
	nat.call("bp_begin", big_entries, [], 0, false, w.protos)
	nat.call("bp_step_place", 0, 4000)
	nat.call("bp_step_extra", 0, 4000, {})
	var layout_us := Time.get_ticks_usec() - t0

	var t1 := Time.get_ticks_usec()
	var packed_buf: PackedFloat32Array = nat.call("bp_pack_transforms", big_xfs, 0, -1)
	var pack_us := Time.get_ticks_usec() - t1

	nat.call("bp_set_check_items", big_items, w.protos, rg, Callable())
	var t2 := Time.get_ticks_usec()
	var big_chk: Dictionary = nat.call("bp_check_step", w, Vector2.ZERO, 0, 0, 4000, 1 << 62, Callable(), Callable())
	var chk_us := Time.get_ticks_usec() - t2
	_check(packed_buf.size() == 4000 * 16 and int(big_chk["check_left"]) == 0,
		"BlueprintPreviewNative bench (4,000 ents): layout %.2f ms, pack %.2f ms, check %.2f ms" % [
			layout_us / 1000.0, pack_us / 1000.0, chk_us / 1000.0])

	for cv_item in w.chunks.values():
		(cv_item as Object).free()
	w.free()


func _test_drag_build_native() -> void:
	var nat: Object = ClassDB.instantiate(&"BlueprintPreviewNative")
	_check(nat.call("drag_follow_step", Vector2i(3, 1), Vector2i(1, 0)) == Vector2i(1, 0)
		and nat.call("drag_follow_step", Vector2i(1, 2), Vector2i(1, 0)) == Vector2i(0, 1)
		and nat.call("drag_follow_step", Vector2i(-2, 0), Vector2i(1, 0)) == Vector2i.ZERO,
		"DragBuild native follow_step: slack, corner turn, backward stall")
	_check(nat.call("drag_wall_step", Vector2i(4, -4)) == Vector2i(1, 0)
		and nat.call("drag_wall_step", Vector2i(2, -5)) == Vector2i(0, -1),
		"DragBuild native wall_step: tie favors x, longer axis wins")
	_check((nat.call("drag_aim", Vector2i(5, 7), Vector2i(1, 1)) as Vector2) == Vector2(5.5, 7.5)
		and (nat.call("drag_aim", Vector2i(5, 7), Vector2i(2, 2)) as Vector2) == Vector2(5.0, 7.0),
		"DragBuild native aim: odd 1x1 -> .5, even 2x2 -> corner")
	var walled := {Vector2i(0, 0): true}
	var wp: Dictionary = nat.call("drag_wall_path", Vector2i(0, 0), Vector2i(3, 3), 20, walled)
	_check((wp["place_tiles"] as Array).size() == 6 and wp["cur"] == Vector2i(3, 3) and bool(wp["done"]),
		"DragBuild native wall_path: diagonal staircase fills 6 joined tiles")
	var interp: Array = nat.call("drag_pole_interp", Vector2i(0, 0), Vector2i(4, 2))
	_check(interp.size() == 4 and interp[3] == Vector2i(4, 2),
		"DragBuild native pole_interp: 4 steps to (4, 2)")
	var bfs: Dictionary = nat.call("drag_belt_follow_steps", Vector2i(0, 0), Vector2i(0, 3), Vector2i(1, 0), 20)
	var bfs2: Dictionary = nat.call("drag_belt_follow_steps", Vector2i(0, 0), Vector2i(5, 2), Vector2i(1, 0), 20)
	_check((bfs["steps"] as Array).size() == 3 and bfs["cur"] == Vector2i(0, 3) and bfs["heading"] == Vector2i(0, 1)
		and (bfs2["steps"] as Array).size() == 6 and bfs2["cur"] == Vector2i(4, 2) and bfs2["heading"] == Vector2i(0, 1),
		"DragBuild native belt_follow_steps: corner turn (%s) & diagonal slack (%s)" % [bfs["cur"], bfs2["cur"]])
	var lsteps: Dictionary = nat.call("drag_line_steps", Vector2i(0, 0), Vector2i(0, -5), Vector2i(0, -1), 10)
	_check((lsteps["steps"] as Array).size() == 5 and lsteps["cur"] == Vector2i(0, -5),
		"DragBuild native line_steps: 5 steps along axis")
	var far_line: Dictionary = nat.call("drag_line_steps", Vector2i(0, 0), Vector2i(100000, 0), Vector2i(1, 0), 1 << 20)
	_check((far_line["steps"] as Array).size() == 256 and far_line["cur"] == Vector2i(256, 0) and bool(far_line["done"]),
		"DragBuild native line_steps: 256 steps at once at most (%d)" % (far_line["steps"] as Array).size())
	var far_poles: Array = nat.call("drag_pole_interp", Vector2i(0, 0), Vector2i(100000, 50000))
	_check(far_poles.size() == 256 and far_poles[0].x == 1 and far_poles[255] == Vector2i(256, 128),
		"DragBuild native pole_interp: the first 256 tiles towards a far cursor (%d)" % far_poles.size())


func _test_rail_blocks_native() -> void:
	var nat: Object = ClassDB.instantiate(&"BlueprintPreviewNative")
	nat.call("rail_set_data", RailPlanner.data())
	var ends: Array = nat.call("rail_ends_for", "straight-rail", 0, Vector2(15, 11))
	_check(ends.size() == 2 and (ends[0][0] as Vector2) == Vector2(15, 10) and (ends[1][0] as Vector2) == Vector2(15, 12),
		"RailBlocks native rail_ends_for: N-S straight-rail at (15,11) -> (15,10) & (15,12)")

	var w: Object = WorldMirror.new()
	w.pick_build_usec = 1 << 40
	w.protos.add_entities([
		[7, "straight-rail", "straight-rail", -1, -1, 1, 1, 130, 120, 110, 2, 2],
		[9930, "rail-signal", "rail-signal", -0.5, -0.5, 0.5, 0.5, 0, 0, 0, 1, 1],
		[9933, "curved-rail-a", "curved-rail-a", -2, -2, 2, 2, 0, 0, 0, 4, 4],
	])
	for cx in range(0, 15):
		w.chunks[Vector2i(cx, 0)] = ChunkView.new()
	w._add([9940, 7, 15 * 256, 11 * 256, 0])
	w._add([9941, 7, 15 * 256, 13 * 256, 0])
	w._add([9942, 9930, 16 * 256 + 128, 12 * 256 + 128, 0])

	var rb: RefCounted = RailBlocks.new()
	var res: Dictionary = rb.snap_and_marks(w, w.protos.entity(9930), Vector2(13.6, 12.3), 8, false)
	var line_cols := {}
	for mk: Dictionary in (res["marks"] as Array):
		if str(mk.get("k", "")) == "line":
			line_cols[(mk["c"] as Color).to_html()] = true
	_check(bool(res["snapped"]) and bool(res["valid"]) and line_cols.size() >= 2,
		"RailBlocks native snap_and_marks: straight split by signal has %d block colors" % line_cols.size())

	# Benchmark: 200 rails graph walk + coloring
	var real_rails: Array = []
	var rail_p: ProtoDB.EntityProto = w.protos.entity(7)
	for i in 200:
		var uid := 10000 + i
		w._add([uid, 7, (20 + i * 2) * 256, 5 * 256, 4])
		var r: Object = w.entities.get(uid)
		if r != null and Vector2(20 + i * 2, 5).distance_to(Vector2(40, 5)) <= 24.0:
			real_rails.append([r, rail_p])
	var t0 := Time.get_ticks_usec()
	var blk_res: Dictionary = nat.call("rail_solve_blocks", w, real_rails, [], Vector2(40, 5), 3.0, true, {}, [], [], 0, 1000)
	var us_blk := Time.get_ticks_usec() - t0
	_check((blk_res["marks"] as Array).size() == real_rails.size() and (blk_res["send_batch"] as Array).is_empty(),
		"RailBlocks native bench: %d-rail graph walk + coloring in %.2f ms" % [real_rails.size(), us_blk / 1000.0])

	var bridge_node := root.get_node_or_null("Bridge")
	if bridge_node != null and bridge_node.message_received.is_connected(rb._on_message):
		bridge_node.message_received.disconnect(rb._on_message)
	for cv_item in w.chunks.values():
		(cv_item as Object).free()
	w.free()
