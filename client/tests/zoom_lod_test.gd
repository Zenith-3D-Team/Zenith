extends SceneTree
## --zoom-lod (zoom_lod.gd): levels of detail by the size on screen in normal play, seamless.
## 1. The maths: pixels a tile, merge distances the same at 1080/1440/2160 lines, the hysteresis band,
##    --zoom-lod-px, the timed fade values and the shaders' copy of the fade length.
## 2. Model levels (world.gd _update_lods -> chunk_view.gd lod_allowed -> ModelLods.level_for) for zooms,
##    distances and resolutions: full detail close, coarser far when zoomed out, no flip-flop in a slow
##    zoom or a wiggle, the character's surroundings never coarser than before, `off` = the old measure.
## 3. Far merges (far_chunks.gd _decide): thresholds by the size on screen, ortho band, `off` = the tiers.
## 4. A merge's and an unmerge's cross-fade over time: complementary screen doors, the end state, fade off.

const TestEnv := preload("res://tests/test_env.gd")
const ZoomLod := preload("res://scripts/world/zoom_lod.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const BeltBlur := preload("res://scripts/world/belt_blur.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const ViewPriority := preload("res://scripts/world/view_priority.gd")
const Switches := preload("res://scripts/switches.gd")

var World: Script
var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("  ok: ", what)


func _initialize() -> void:
	TestEnv.isolate("zoom-lod-test")
	_run.call_deferred()


## The angled view: `d` tiles from the focus, pitched 50 degrees, looking north at it.
static func place(cam: Camera3D, focus: Vector2, d: float, pitch := 50.0) -> void:
	var f := Vector3(focus.x, 0.0, focus.y)
	var p := deg_to_rad(pitch)
	cam.global_position = f + Vector3(0.0, d * sin(p), d * cos(p))
	cam.look_at(f, Vector3.UP)


func _run() -> void:
	print("--- zoom_lod_test ---")
	World = load("res://scripts/world/world.gd")
	var was_on := ZoomLod.on
	var was_fade := ZoomLod.fade_on
	ZoomLod.on = true
	ZoomLod.fade_on = true
	_maths()
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.fov = 35.0
	cam.make_current()
	# A real picture: 1080 lines (headless starts at 64) and Level of detail Medium.
	root.size = Vector2i(1920, 1080)
	ModelLods.apply_quality("medium", root)
	_model_levels(cam)
	_far_merges(cam)
	_fades()
	ZoomLod.on = was_on
	ZoomLod.fade_on = was_fade
	ChunkView.zoom_guard_on = false
	print("zoom_lod_test: %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)


func _maths() -> void:
	print("\n1. Maths")
	var d1080 := ZoomLod.distances(35.0, 1080.0)
	check(absf(d1080.x - 95.1) < 0.3, "merge at 95 tiles from the camera at 1080 lines, 35 deg (got %.2f)" % d1080.x)
	check(absf(d1080.y - d1080.x / ZoomLod.FULL_SHARE) < 0.01, "whole again at %.1f tiles (the band)" % d1080.y)
	for lines: float in [1440.0, 2160.0]:
		check(ZoomLod.distances(35.0, lines).is_equal_approx(d1080), "%d lines merge where 1080 does" % int(lines))
	check(ZoomLod.distances(35.0, 720.0).x < d1080.x, "720 lines (bigger pixels) merge nearer")
	check(is_equal_approx(ZoomLod.px_at(85.6, 35.0, 2160.0), ZoomLod.px_at(85.6, 35.0, 1080.0)), "px a tile the same at 4K and 1080p")
	check(absf(ZoomLod.px_at(140.0, 35.0, 1080.0) - 12.2) < 0.1, "the furthest default zoom draws its focus at 12 px a tile at 1080p")
	# The circle round the character: 40 tiles zoomed in, NEAR_MIN zoomed out, smoothly between.
	check(is_equal_approx(ZoomLod.near_radius(30.0, 40.0), 40.0) and is_equal_approx(ZoomLod.near_radius(ZoomLod.MERGE_PX, 40.0), ZoomLod.NEAR_MIN)
		and is_equal_approx(ZoomLod.near_radius(5.0, 40.0), ZoomLod.NEAR_MIN), "near circle 40 tiles at 30 px, %d at %d px and below" % [int(ZoomLod.NEAR_MIN), int(ZoomLod.MERGE_PX)])
	var r_prev := 0.0
	var r_mono := true
	for k in 40:
		var r := ZoomLod.near_radius(10.0 + float(k) * 0.5, 40.0)
		if r < r_prev - 1e-6:
			r_mono = false
		r_prev = r
	check(r_mono, "near circle grows steadily with the tiles' size")
	# The band: a slow sweep down and up switches once each way, a wiggle inside the band never.
	var merged := false
	var flips := 0
	var merged_at := -1.0
	var whole_at := -1.0
	var px := 30.0
	while px > 4.0:
		var m := ZoomLod.merged_at(px, merged)
		if m != merged:
			flips += 1
			merged_at = px
		merged = m
		px -= 0.25
	while px < 30.0:
		var m := ZoomLod.merged_at(px, merged)
		if m != merged:
			flips += 1
			whole_at = px
		merged = m
		px += 0.25
	check(flips == 2, "sweep 30 -> 4 -> 30 px a tile switches twice (got %d)" % flips)
	check(merged_at < ZoomLod.MERGE_PX and merged_at > ZoomLod.MERGE_PX - 0.3, "merged just under %.1f px (at %.2f)" % [ZoomLod.MERGE_PX, merged_at])
	check(whole_at > ZoomLod.MERGE_PX * ZoomLod.FULL_SHARE, "whole again only past %.1f px (at %.2f)" % [ZoomLod.MERGE_PX * ZoomLod.FULL_SHARE, whole_at])
	for start: bool in [false, true]:
		var st := start
		var changes := 0
		for k in 40:
			var w := ZoomLod.MERGE_PX + 0.2 + 4.0 * absf(sin(float(k)))  # inside the band (18 .. 22.5)
			var m := ZoomLod.merged_at(w, st)
			if m != st:
				changes += 1
			st = m
		check(changes == 0, "a wiggle inside the band keeps a %s chunk so (%d changes)" % ["merged" if start else "whole", changes])
	check(is_equal_approx(ZoomLod.merge_px(2.2), ZoomLod.MERGE_PX * 2.2) and is_equal_approx(ZoomLod.merge_px(0.7), ZoomLod.MERGE_PX * 0.7), "Level of detail's merge scale (Low 2.2, Ultra 0.7)")
	Switches.set_test_args(PackedStringArray(["--zoom-lod-px=6", "--zoom-lod-near=24"]))
	ZoomLod.reload()
	check(is_equal_approx(ZoomLod.merge_px(), 6.0) and ZoomLod.on, "--zoom-lod-px=6 sets the merge size")
	check(is_equal_approx(ZoomLod.near_radius(1.0, 40.0), 24.0), "--zoom-lod-near=24 sets the zoomed-out circle")
	Switches.set_test_args(PackedStringArray(["--zoom-lod=off", "--zoom-lod-fade=off"]))
	ZoomLod.reload()
	check(not ZoomLod.on and not ZoomLod.fade_on and is_equal_approx(ZoomLod.px, ZoomLod.MERGE_PX), "--zoom-lod=off, --zoom-lod-fade=off read")
	Switches.reset_cache()
	ZoomLod.reload()
	ZoomLod.on = true
	ZoomLod.fade_on = true
	# Timed fade values, as the shaders work them out.
	var fin := ZoomLod.fade_in_value(100.0)
	var fout := ZoomLod.fade_out_value(100.0)
	check(fin >= ZoomLod.FADE_TIMED and fout <= -ZoomLod.FADE_TIMED, "timed values past +-%.0f" % ZoomLod.FADE_TIMED)
	check(is_equal_approx(ZoomLod.shown(fin, 100.0), 0.0) and is_equal_approx(ZoomLod.shown(fin, 100.0 + ZoomLod.FADE_SECONDS * 0.5), 0.5)
		and is_equal_approx(ZoomLod.shown(fin, 101.0), 1.0), "fade in 0 -> 0.5 -> 1")
	check(is_equal_approx(ZoomLod.shown(fout, 100.0), 2.0) and is_equal_approx(ZoomLod.shown(fout, 101.0), 3.0), "fade out 2 (whole) -> 3 (gone)")
	var wrap := ZoomLod.fade_in_value(ZoomLod.ROLLOVER - 0.1)
	check(is_equal_approx(ZoomLod.shown(wrap, 0.1), 0.5), "a fade across the clock's rollover")
	check(is_equal_approx(ZoomLod.shown(1.0, 5.0), 1.0) and is_equal_approx(ZoomLod.shown(0.25, 5.0), 0.25), "the model levels' own values pass as they are")
	# The shaders' copy of the fade length, and f3d_time declared whatever the clock.
	for path: String in ["res://shaders/factorio_material.gdshaderinc", "res://shaders/far_merged.gdshader", "res://shaders/far_tree_crown.gdshader"]:
		var text := FileAccess.get_file_as_string(path).replace("\r\n", "\n")
		var at := text.find("#define F3D_ZFADE_SECONDS ")
		var secs := float(text.substr(at + 26, 8).get_slice("\n", 0)) if at >= 0 else -1.0
		check(is_equal_approx(secs, ZoomLod.FADE_SECONDS), "%s fades over %.2f s as zoom_lod.gd (%.2f)" % [path.get_file(), ZoomLod.FADE_SECONDS, secs])
		check(text.find("lod_fade >= 10.0") >= 0 and text.find("instance uniform float f3d_lod_fade") >= 0, "%s reads the timed values" % path.get_file())
	var inc := FileAccess.get_file_as_string("res://shaders/factorio_material.gdshaderinc").replace("\r\n", "\n")
	var decl := inc.find("global uniform float f3d_time;")
	var timed := inc.find("#ifdef F3D_SHADER_TIME\n#define F3D_TIME TIME")
	check(decl >= 0 and timed >= 0 and decl < timed, "factorio_material declares f3d_time outside the F3D_SHADER_TIME switch")


## The tiles of error a chunk is allowed for the world's last LOD pass.
static func allowed_for(w: Node, cv) -> float:
	return cv.lod_allowed(w.lod_at, w.lod_per_tile, w.lod_flat)


func _model_levels(cam: Camera3D) -> void:
	print("\n2. Model levels")
	var w: Node = World.new()
	root.add_child(w)
	w.lod_by_camera = false
	w._focus = Vector2(16.0, 16.0)
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	var levels: Array = [[null, 0.15, 0.0], [null, 0.4, 0.0], [null, 1.0, 0.0]]  # errors in tiles, as a model's
	var coords: Array = [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, -2), Vector2i(0, -3), Vector2i(0, -5), Vector2i(0, 3)]
	var cvs: Array = []
	for c: Vector2i in coords:
		var cv = ChunkView.new()
		cv.coord = c
		cvs.append(cv)
	var lines := w.get_viewport().get_visible_rect().size.y
	print("  (window %d lines, Level of detail %s: %.2f px, counted %d)" % [int(lines), ModelLods.quality_name, ModelLods.lod_threshold, int(ModelLods.counted_lines(lines))])
	var table: Array = []
	for d: float in [20.0, 30.0, 48.0, 70.0, 100.0, 140.0]:
		place(cam, w._focus, d)
		ZoomLod.on = false
		w._update_lods(0.0)
		check(not ChunkView.zoom_guard_on, "d %d off: no guard" % int(d))
		check(is_equal_approx(w.lod_at.x, 16.0) and is_equal_approx(w.lod_at.z, 16.0) and is_equal_approx(w.lod_at.y, w._char_zoom_y),
			"d %d off: measured from the character at the zoom's height as before" % int(d))
		var old: Array = []
		for cv in cvs:
			old.append(allowed_for(w, cv))
		ZoomLod.on = true
		w._update_lods(0.0)
		check(ChunkView.zoom_guard_on and w.lod_at.is_equal_approx(cam.global_position), "d %d on: measured from the camera" % int(d))
		var row := "  d %3d:" % int(d)
		for i in cvs.size():
			var cv = cvs[i]
			var a := allowed_for(w, cv)
			if cv.guarded():
				check(a <= float(old[i]) + 1e-6, "d %d chunk %s by the character: no coarser than before (%.4f <= %.4f)" % [int(d), cv.coord, a, old[i]])
			row += " %s %d->%d" % [cv.coord, ModelLods.level_for(levels, 0, float(old[i])), ModelLods.level_for(levels, 0, a)]
		table.append(row)
		if d <= 30.0:
			check(ModelLods.level_for(levels, 0, allowed_for(w, cvs[0])) == 0, "d %d: the character's chunk at full detail" % int(d))
	print("  levels before -> with --zoom-lod per chunk (0 = full):")
	for r: String in table:
		print(r)
	# Zoomed out, a chunk 160 tiles north (far side of the view) is measured from the camera, coarser.
	place(cam, w._focus, 140.0)
	ZoomLod.on = false
	w._update_lods(0.0)
	var far_old := allowed_for(w, cvs[5])
	ZoomLod.on = true
	w._update_lods(0.0)
	var far_new := allowed_for(w, cvs[5])
	check(far_new > far_old * 1.2, "furthest zoom: a chunk on the view's far side allows more error from the camera (%.3f vs %.3f)" % [far_new, far_old])
	check(ModelLods.level_for(levels, 0, far_new) > ModelLods.level_for(levels, 0, far_old), "furthest zoom: that chunk a level coarser")
	# A slow zoom out and in: each chunk's level only steps one way each way; a wiggle never flips.
	for i in [3, 4, 5]:
		var cv = cvs[i]
		var level := 0
		var down := 0
		var up := 0
		var d := 20.0
		while d <= 140.0:
			place(cam, w._focus, d)
			w._update_lods(0.0)
			var next := ModelLods.level_for(levels, level, allowed_for(w, cv))
			if next < level:
				down += 1
			level = next
			d += 0.5
		var coarsest := level
		while d >= 20.0:
			place(cam, w._focus, d)
			w._update_lods(0.0)
			var next := ModelLods.level_for(levels, level, allowed_for(w, cv))
			if next > level:
				up += 1
			level = next
			d -= 0.5
		check(down == 0 and up == 0, "chunk %s: zooming out never steps finer, zooming in never coarser (%d, %d)" % [cv.coord, down, up])
		check(coarsest >= level, "chunk %s: coarser zoomed out (%d) than in (%d)" % [cv.coord, coarsest, level])
	# Wiggle round each switch: find where the far chunk switches, then move 0.5 tiles back and forth.
	var cvw = cvs[5]
	place(cam, w._focus, 20.0)
	w._update_lods(0.0)
	var lv := ModelLods.level_for(levels, 0, allowed_for(w, cvw))
	var dd := 20.25
	var switch_d := -1.0
	while dd <= 140.0 and switch_d < 0.0:
		place(cam, w._focus, dd)
		w._update_lods(0.0)
		var n := ModelLods.level_for(levels, lv, allowed_for(w, cvw))
		if n != lv:
			switch_d = dd
		lv = n
		dd += 0.25
	var wiggles := 0
	if switch_d > 0.0:
		for k in 20:
			place(cam, w._focus, switch_d + (0.5 if k % 2 == 0 else -0.5))
			w._update_lods(0.0)
			var n := ModelLods.level_for(levels, lv, allowed_for(w, cvw))
			if n != lv:
				wiggles += 1
			lv = n
	check(switch_d > 0.0 and wiggles <= 1, "chunk %s: a +-0.5 tile wiggle at its switch (%.1f) flips at most once (%d)" % [cvw.coord, switch_d, wiggles])
	# Resolutions: the same picture at 1440 and 2160 lines allows the same (Level of detail counts lines up to max_lines).
	var r0 := root.size
	var got: Array = []
	for size: Vector2i in [Vector2i(2560, 1440), Vector2i(3840, 2160)]:
		root.size = size
		place(cam, w._focus, 100.0)
		w._update_lods(0.0)
		got.append([w.get_viewport().get_visible_rect().size.y, allowed_for(w, cvs[5])])
	if is_equal_approx(float(got[0][0]), 1440.0) and is_equal_approx(float(got[1][0]), 2160.0):
		check(ModelLods.max_lines > 1440.0 or is_equal_approx(float(got[0][1]), float(got[1][1])), "1440 and 2160 lines allow the same error (%.4f, %.4f)" % [got[0][1], got[1][1]])
	else:
		print("  (window size can't change headless: %s; resolution check left to the maths)" % str(got))
	root.size = r0
	# Orthographic (F6/F7): flat everywhere, the character's surroundings no coarser than before.
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 60.0
	place(cam, w._focus, 100.0)
	ZoomLod.on = false
	w._update_lods(0.0)
	var ortho_old := allowed_for(w, cvs[0])
	ZoomLod.on = true
	w._update_lods(0.0)
	check(w.lod_flat > 0.0 and allowed_for(w, cvs[0]) <= ortho_old + 1e-6, "ortho: flat error, the character's chunk no coarser (%.4f <= %.4f)" % [allowed_for(w, cvs[0]), ortho_old])
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	for cv in cvs:
		cv.free()
	w.queue_free()


func _far_merges(cam: Camera3D) -> void:
	print("\n3. Far merges")
	var w: Node = World.new()
	root.add_child(w)
	w.lod_by_camera = false
	w._focus = Vector2(0.0, 0.0)
	var fc: Node = FarChunks.new()
	root.add_child(fc)
	fc.world = w
	var lines := ZoomLod.picture_lines(cam.get_viewport())
	var s: float = clampf(fc.lod_scale * FarChunks.merge_sooner, FarChunks.LOD_SCALE_MIN, FarChunks.LOD_SCALE_MAX)
	for d: float in [30.0, 80.0, 140.0]:
		place(cam, w._focus, d)
		ZoomLod.on = true
		fc.reset_decide()
		fc._check_timer = 1.0
		fc._decide(1.0)
		var want := ZoomLod.distances(cam.fov, lines, fc.lod_scale)
		check(is_equal_approx(fc.detail_distance(), want.x), "d %d on: merged past %.1f tiles from the camera (got %.1f)" % [int(d), want.x, fc.detail_distance()])
		check(fc._pass_at.is_equal_approx(cam.global_position), "d %d on: measured from the camera" % int(d))
		var focus_px := ZoomLod.px_at(d, cam.fov, lines)
		var want_near := minf(minf(FarChunks.NEAR_FOCUS, maxf(16.0, want.y * 0.65)), ZoomLod.near_radius(focus_px, FarChunks.NEAR_FOCUS, fc.lod_scale))
		check(is_equal_approx(fc._pass_near_focus, want_near), "d %d on: whole round the character %.1f tiles (focus at %.1f px a tile; got %.1f)" % [int(d), want_near, focus_px, fc._pass_near_focus])
		check(fc._pass_near_slack <= maxf(ZoomLod.NEAR_SLACK_MIN, want_near * ZoomLod.NEAR_SLACK_SHARE) + 1e-4, "d %d on: the circle's band %.1f tiles" % [int(d), fc._pass_near_slack])
		check(fc.zoom_state()["z_mode"] == 1, "d %d on: zoom_state says so" % int(d))
		ZoomLod.on = false
		fc.reset_decide()
		fc._check_timer = 1.0
		fc._decide(1.0)
		var tier := FarChunks.char_zoom_tier_for(0, ViewPriority.camera_zoom_distance(cam, w._focus)) if ViewPriority.char_lod_zoom else 0
		var exp_off: float = FarChunks.CHAR_MERGE_FROM * float(FarChunks.CHAR_ZOOM_SCALE[tier]) / s
		check(is_equal_approx(fc.detail_distance(), exp_off), "d %d off: the character tiers as before (%.1f, got %.1f)" % [int(d), exp_off, fc.detail_distance()])
	# Orthographic: one size on screen for every chunk, with the band.
	ZoomLod.on = true
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	var px_lines := ZoomLod.counted(lines)
	for case: Array in [[px_lines / (ZoomLod.MERGE_PX * 2.0), false], [px_lines / 5.0, true], [px_lines / (ZoomLod.MERGE_PX * 1.1), true], [px_lines / (ZoomLod.MERGE_PX * 2.0), false], [px_lines / (ZoomLod.MERGE_PX * 1.1), false]]:
		cam.size = float(case[0])
		fc.reset_decide()
		fc._check_timer = 1.0
		fc._decide(1.0)
		check(fc._pass_ortho and fc._pass_ortho_far == bool(case[1]), "ortho %.0f px a tile -> merged %s" % [px_lines / cam.size, case[1]])
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	print("  merge / whole-again distances from the camera (tiles) at 35 deg, 1080 lines, by Level of detail's scale:")
	for q: Array in [["low", 2.2], ["medium", 1.0], ["high", 0.85], ["ultra", 0.7]]:
		var dq := ZoomLod.distances(35.0, 1080.0, float(q[1]))
		print("    %s: %.0f / %.0f" % [q[0], dq.x, dq.y])
	fc.queue_free()
	w.queue_free()


## Steps the shaders' clock (BeltBlur.shader_time, what fades are timed by) as frames would.
func _clock(seconds: float) -> void:
	BeltBlur.shader_time = fposmod(BeltBlur.shader_time + seconds, 3600.0)


func _fades() -> void:
	print("\n4. Merge and unmerge cross-fades")
	var w: Node = World.new()
	root.add_child(w)
	var fc: Node = w.far_chunks  # (built() finds it through the chunk's parent)
	fc.world = w
	if fc.get_parent() == null:
		w.add_child(fc)
	var cv = ChunkView.new()
	cv.coord = Vector2i(3, 0)
	w.add_child(cv)
	w.chunks[cv.coord] = cv
	var body := BoxMesh.new()
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = MultiMesh.new()
	mmi.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mmi.multimesh.mesh = body
	mmi.multimesh.instance_count = 1
	cv.add_child(mmi)
	cv._nodes[body] = mmi
	var st = cv.far
	st.counts[body] = 1
	st.full = true
	st.far = true
	st.covers = true
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	check(fc._fade_ok(cv), "a shown chunk fades")
	check(fc._fade_to_merged(cv, true), "merge: fade started")
	var vm: float = mmi.get_instance_shader_parameter(&"f3d_lod_fade")
	var vn: float = st.node.get_instance_shader_parameter(&"f3d_lod_fade")
	check(vm <= -ZoomLod.FADE_TIMED and vn >= ZoomLod.FADE_TIMED, "merge: MultiMesh fading out (%.2f), merged mesh in (%.2f)" % [vm, vn])
	check(mmi.visible and fc.zfading(cv) and cv.merge_fading, "merge: MultiMesh still shown during the fade")
	# Over frames: the two screen doors are each other's complement (no hole, no double), ending swapped.
	var t0 := -vn - ZoomLod.FADE_TIMED if vn < 0.0 else vn - ZoomLod.FADE_TIMED
	var mono := true
	var complement := true
	var prev := -1.0
	for k in 11:
		var now := t0 + ZoomLod.FADE_SECONDS * float(k) / 10.0
		var n := ZoomLod.shown(vn, now)
		var m := ZoomLod.shown(vm, now)
		if n < prev:
			mono = false
		prev = n
		if not is_equal_approx(n, m - 2.0):
			complement = false
	check(mono and complement, "merge over 10 frames: merged 0 -> 1, MultiMesh 2 -> 3, complementary")
	check(is_equal_approx(ZoomLod.shown(vn, t0 + ZoomLod.FADE_SECONDS), 1.0) and is_equal_approx(ZoomLod.shown(vm, t0 + ZoomLod.FADE_SECONDS), 3.0), "merge: ends with the merged mesh whole, the MultiMesh gone")
	fc._zfades_tick()
	check(mmi.visible and fc.zfading(cv), "merge: not ended before its time")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	check(not mmi.visible and st.hidden.has(mmi) and not fc.zfading(cv) and not cv.merge_fading, "merge: at its end the MultiMesh hidden behind the merged mesh")
	check(float(mmi.get_instance_shader_parameter(&"f3d_lod_fade")) == 1.0 and float(st.node.get_instance_shader_parameter(&"f3d_lod_fade")) == 1.0, "merge: fades put back to whole")
	# Unmerge through the decision itself: the camera next to the chunk.
	var near_look := func() -> void:
		fc._pass_todo = [cv.coord]
		fc._pass_next = 0
		fc._decide_incremental = false
		fc._pass_points.clear()
		fc._pass_looks.clear()
		fc._pass_ortho = false
		fc._pass_at = Vector3(112.0, 20.0, 16.0)
		fc._pass_focus = Vector2(112.0, 16.0)
		fc._pass_from = 85.0
		fc._pass_full = 68.0
		fc._decide_slice(0, false)
	near_look.call()
	check(not st.far and mmi.visible and st.hidden.is_empty(), "unmerge: MultiMesh shown again, no build")
	check(st.node != null and fc.zfading(cv), "unmerge: merged mesh kept while it fades out")
	check(float(mmi.get_instance_shader_parameter(&"f3d_lod_fade")) >= ZoomLod.FADE_TIMED and float(st.node.get_instance_shader_parameter(&"f3d_lod_fade")) <= -ZoomLod.FADE_TIMED,
		"unmerge: MultiMesh fading in, merged mesh out")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	check(st.node == null and not fc.zfading(cv) and float(mmi.get_instance_shader_parameter(&"f3d_lod_fade")) == 1.0, "unmerge: at its end the merged mesh gone, the MultiMesh whole")
	# Turning back during a fade finishes it first: merge again, then unmerge before its end.
	st.far = true
	st.covers = true
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	fc._fade_to_merged(cv, true)
	near_look.call()
	check(not st.far and mmi.visible and st.node != null and fc.zfading(cv), "turned back mid-fade: the merge finished, the unmerge fading")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	check(st.node == null and mmi.visible, "turned back mid-fade: ends whole")
	# Fade off (and --zoom-lod=off): switched at once, as before.
	for which: String in ["fade", "zoom"]:
		st.far = true
		st.covers = true
		st.node = MeshInstance3D.new()
		st.node.mesh = BoxMesh.new()
		cv.add_child(st.node)
		FarChunks._hide_full(cv)
		if which == "fade":
			ZoomLod.fade_on = false
		else:
			ZoomLod.on = false
		check(not fc._fade_ok(cv), "%s off: no fade" % which)
		near_look.call()
		check(st.node == null and mmi.visible and not fc.zfading(cv) and float(mmi.get_instance_shader_parameter(&"f3d_lod_fade")) == 1.0, "%s off: unmerged at once" % which)
		ZoomLod.on = true
		ZoomLod.fade_on = true
	# A chunk built whole again under its merged mesh (first seen far): only the merged mesh fades out.
	st.far = false
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	cv.pending.clear()
	FarChunks.built(cv, null)
	check(st.node != null and fc.zfading(cv) and float(st.node.get_instance_shader_parameter(&"f3d_lod_fade")) <= -ZoomLod.FADE_TIMED, "built whole again: the merged mesh fades out")
	FarChunks.built(cv, null)
	check(st.node != null and fc.zfading(cv), "built again during that fade: not dropped at once")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	check(st.node == null and not fc.zfading(cv), "built whole again: the merged mesh gone at the fade's end")
	# Unmerge after a rebuild over frames (first seen far): MultiMeshes the build makes while the merged mesh
	# stands in are held hidden, then all fade in together as it fades out; none at full strength before.
	cv._nodes.erase(body)
	mmi.queue_free()
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	st.full = false
	var body2 := BoxMesh.new()
	st.counts[body2] = 1
	cv.pending.append(null)  # more to add after this frame
	var made: Array = []
	for key in [body, [body2, 0]]:
		var nm := MultiMeshInstance3D.new()
		nm.multimesh = MultiMesh.new()
		cv.add_child(nm)
		cv._nodes[key] = nm
		FarChunks.added(cv, key, nm)
		made.append(nm)
	FarChunks.built(cv, false)
	var held := made.all(func(m: MultiMeshInstance3D) -> bool: return not m.visible and st.hidden.has(m))
	check(held and st.node != null and not fc.zfading(cv), "rebuild over frames: its first MultiMeshes held hidden behind the merged mesh")
	cv.pending.clear()
	FarChunks.built(cv, null)
	var fading_in := made.all(func(m: MultiMeshInstance3D) -> bool: return m.visible and float(m.get_instance_shader_parameter(&"f3d_lod_fade")) >= ZoomLod.FADE_TIMED)
	check(fading_in and st.hidden.is_empty(), "unmerge after a rebuild: every new MultiMesh shown fading in, none at full strength")
	check(st.node != null and fc.zfading(cv) and float(st.node.get_instance_shader_parameter(&"f3d_lod_fade")) <= -ZoomLod.FADE_TIMED, "unmerge after a rebuild: the merged mesh fading out")
	var vin: float = (made[0] as MultiMeshInstance3D).get_instance_shader_parameter(&"f3d_lod_fade")
	var vout: float = st.node.get_instance_shader_parameter(&"f3d_lod_fade")
	check(is_equal_approx(vin, -vout), "unmerge after a rebuild: the two fades start together (complementary)")
	var late := MultiMeshInstance3D.new()
	late.multimesh = MultiMesh.new()
	cv.add_child(late)
	cv._nodes[[body2, 1]] = late
	FarChunks.added(cv, [body2, 1], late)
	check(late.visible and is_equal_approx(float(late.get_instance_shader_parameter(&"f3d_lod_fade")), vin), "a MultiMesh made during that fade joins it")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	var whole := (made + [late]).all(func(m: MultiMeshInstance3D) -> bool: return m.visible and float(m.get_instance_shader_parameter(&"f3d_lod_fade")) == 1.0)
	check(st.node == null and not fc.zfading(cv) and whole, "unmerge after a rebuild: at its end the merged mesh gone, every MultiMesh whole")
	# A MultiMesh added while the chunk fades to its merged mesh joins the fade-out, not hidden at once.
	var nm1: MultiMeshInstance3D = made[0]
	st.far = true
	st.covers = true
	st.full = true
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	check(fc._fade_to_merged(cv, true), "merge again: fade started")
	var add2 := MultiMeshInstance3D.new()
	add2.multimesh = MultiMesh.new()
	cv.add_child(add2)
	cv._nodes[[body2, 2]] = add2
	FarChunks.added(cv, [body2, 2], add2)
	FarChunks.built(cv, null)
	check(add2.visible and nm1.visible and fc.zfading(cv) and float(add2.get_instance_shader_parameter(&"f3d_lod_fade")) <= -ZoomLod.FADE_TIMED,
		"build during a merge fade: the fade kept, the new MultiMesh fading out with it")
	_clock(ZoomLod.FADE_SECONDS + 0.02)
	fc._zfades_tick()
	check(not add2.visible and not nm1.visible and st.hidden.has(add2) and not fc.zfading(cv), "build during a merge fade: all hidden at its end")
	# The fade ends by the shaders' clock, not the wall clock (--fixed-fps: shader time by frames).
	st.far = false
	FarChunks._show_held(cv)
	fc._fade_out_merged(cv)
	check(fc.zfading(cv), "fixed-fps: unmerge fading")
	OS.delay_msec(int(ZoomLod.FADE_SECONDS * 1000.0) + 60)  # wall time past the fade, shader time not
	_clock(ZoomLod.FADE_SECONDS * 0.5)
	fc._zfades_tick()
	check(fc.zfading(cv) and st.node != null, "fixed-fps: not cut off while the shader is half-way, whatever the wall clock")
	_clock(ZoomLod.FADE_SECONDS * 0.5 + 0.01)
	fc._zfades_tick()
	check(not fc.zfading(cv) and st.node == null, "fixed-fps: ended once the shader's fade completed")
	# Across the clock's rollover too.
	BeltBlur.shader_time = 3599.9
	st.node = MeshInstance3D.new()
	st.node.mesh = BoxMesh.new()
	cv.add_child(st.node)
	fc._fade_out_merged(cv)
	BeltBlur.shader_time = 0.2
	fc._zfades_tick()
	check(fc.zfading(cv), "rollover: 0.3 s in, still fading")
	BeltBlur.shader_time = 0.31
	fc._zfades_tick()
	check(not fc.zfading(cv), "rollover: ended after 0.41 s")
	# A cut (settle_now) never fades.
	fc._no_fade = true
	check(not fc._fade_ok(cv), "a cut settles without fades")
	fc._no_fade = false
	w.queue_free()
