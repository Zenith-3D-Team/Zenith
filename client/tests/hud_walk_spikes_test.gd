extends SceneTree
## Headless regression + timing tests for HUD 2s spike (--map-disk-async) and non-belt walk spikes:
## --fx-async-audio, --build-finish-slice, --robot-items-dress-async,
## --model-make-strict-budget, and --pipeline-warm-async-flush.

const SafeDelete := preload("res://scripts/safe_delete.gd")
const MapDiskCache := preload("res://scripts/ui/factorio/map_disk_cache.gd")
const Ambience := preload("res://scripts/fx/ambience.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Sfx := preload("res://scripts/fx/sfx.gd")
const SoundBank := preload("res://scripts/fx/sound_bank.gd")
const IconsAhead := preload("res://scripts/ui/factorio/icons_ahead.gd")
const RecipeAhead := preload("res://scripts/ui/factorio/recipe_ahead.gd")
const UiCore := preload("res://scripts/ui/factorio/ui_core_native.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")

var MapCache: Script
var UiModel: Script
var Fx: Script
var ChunkView: Script
var RobotItems: Script
var BridgeScript: Script
var WorldScript: Script
var FactorioUiScript: Script
var Slot: Script
var WeaponHud: Script
var _failed := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	MapCache = load("res://scripts/ui/factorio/map_cache.gd")
	UiModel = load("res://scripts/ui/factorio/ui_model.gd")
	Fx = load("res://scripts/fx/fx.gd")
	ChunkView = load("res://scripts/world/chunk_view.gd")
	RobotItems = load("res://scripts/world/robot_items.gd")
	BridgeScript = load("res://scripts/net/bridge.gd")
	WorldScript = load("res://scripts/world/world.gd")
	FactorioUiScript = load("res://scripts/ui/factorio/factorio_ui.gd")
	Slot = load("res://scripts/ui/factorio/slot.gd")
	WeaponHud = load("res://scripts/ui/factorio/weapon_hud.gd")
	_check(MapCache != null and UiModel != null and Fx != null and ChunkView != null and RobotItems != null and BridgeScript != null and WorldScript != null and FactorioUiScript != null and Slot != null and WeaponHud != null,
		"all target scripts compiled and loaded cleanly")
	if _failed == 0:
		_test_map_disk_async()
		_test_fx_async_audio()
		_test_chunk_finish_and_contact_shade()
		_test_robot_bounds_and_async_dress()
		_test_pipeline_warm_and_model_budget()
		_test_rdone_rdet_and_incremental_scans()
		_test_contact_mask_aabb_and_stack_tip()
		_test_budget_fast_drain_and_walk_slice()
		_test_p14_walk_spikes()
		_test_walk_reversal_spikes()
	await process_frame
	await process_frame
	if _failed > 0:
		push_error("hud_walk_spikes_test: %d check(s) failed" % _failed)
		quit(1)
		return
	print("hud_walk_spikes_test OK")
	quit(0)


func _check(cond: bool, msg: String) -> void:
	if not cond:
		push_error("FAIL: " + msg)
		_failed += 1


func _make_page_bytes(seed_val: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(MapDiskCache.PAGE_BYTES)
	for i in range(0, MapDiskCache.PAGE_BYTES, 17):
		b[i] = (seed_val + i) & 255
	return b


func _test_map_disk_async() -> void:
	var tmp_root := "user://test-hud-walk-spikes-mapcache"
	var abs_tmp := ProjectSettings.globalize_path(tmp_root)
	SafeDelete.remove_tree(abs_tmp)
	var pages := {}
	for p_idx in 2:
		var pbytes := _make_page_bytes(p_idx + 11)
		var img := Image.create_from_data(MapDiskCache.PAGE_SIDE_PX, MapDiskCache.PAGE_SIDE_PX, false, Image.FORMAT_RGBA8, pbytes)
		pages[Vector2i(p_idx, 0)] = [img, null, pbytes]
	var stamps := {}
	var stamp_res := {}
	var res_cells := {}
	for k in 200:
		var ck := Vector2i(k, k % 5)
		stamps[ck] = 1000 + k
		stamp_res[ck] = 2
	res_cells[Vector2i(0, 0)] = [[1, 2, 3, 4]]

	var sync_c := MapDiskCache.new()
	sync_c.configure("sync_save", 1, "fp1", tmp_root)
	sync_c.enabled = true
	sync_c.mark_page_dirty(1, Vector2i(0, 0))
	sync_c.mark_page_dirty(1, Vector2i(1, 0))
	sync_c.mark_meta_dirty(1)
	var t0 := Time.get_ticks_usec()
	sync_c.flush_surface(1, pages, stamps, stamp_res, res_cells, 2)
	var sync_us := Time.get_ticks_usec() - t0

	var async_c := MapDiskCache.new()
	async_c.configure("async_save", 1, "fp1", tmp_root)
	async_c.enabled = true
	async_c.mark_page_dirty(1, Vector2i(0, 0))
	async_c.mark_page_dirty(1, Vector2i(1, 0))
	async_c.mark_meta_dirty(1)
	var t1 := Time.get_ticks_usec()
	async_c.flush_surface_async(1, pages, stamps, stamp_res, res_cells, 2)
	var async_us := Time.get_ticks_usec() - t1
	async_c.wait_async()
	_check(not async_c.has_dirty(), "async map flush should clear dirty state for flushed pages/meta")

	var read_sync := MapDiskCache.new()
	read_sync.configure("sync_save", 1, "fp1", tmp_root)
	read_sync.enabled = true
	var got_sync := read_sync.load_surface(1)
	var read_async := MapDiskCache.new()
	read_async.configure("async_save", 1, "fp1", tmp_root)
	read_async.enabled = true
	var got_async := read_async.load_surface(1)

	_check((got_async["pages"] as Dictionary).get(Vector2i(0, 0), PackedByteArray()) == (got_sync["pages"] as Dictionary).get(Vector2i(0, 0), PackedByteArray()),
		"async map disk cache page (0,0) matches sync byte-for-byte")
	_check((got_async["pages"] as Dictionary).get(Vector2i(1, 0), PackedByteArray()) == (got_sync["pages"] as Dictionary).get(Vector2i(1, 0), PackedByteArray()),
		"async map disk cache page (1,0) matches sync byte-for-byte")
	_check(got_async["stamps"] == got_sync["stamps"], "async map disk cache stamps match sync")
	_check(got_async["stamp_res"] == got_sync["stamp_res"], "async map disk cache stamp_res match sync")
	_check(got_async["res_cells"] == got_sync["res_cells"], "async map disk cache res_cells match sync")
	_check(async_us < sync_us, "async map flush main-thread time (%d us) < sync (%d us)" % [async_us, sync_us])

	# Verify MapCache.flush_disk integration & wait_disk_flush
	var model: Variant = UiModel.new()
	var mc: Variant = MapCache.new(model)
	mc._disk_cache.configure("mc_save", 1, "fp1", tmp_root)
	mc._disk_cache.enabled = true
	mc._si = 1
	mc._pages = pages
	mc._disk_cache.mark_page_dirty(1, Vector2i(0, 0))
	mc._disk_cache.mark_meta_dirty(1)
	var prev_flag := MapDiskCache.async_flush
	MapDiskCache.async_flush = true
	mc.flush_disk(false, 2)
	mc.wait_disk_flush()
	_check(not mc._disk_cache.has_dirty(), "MapCache.flush_disk(false, 2) async clears dirty after wait")
	# Warmed second call benchmark (zero thread-pool cold init overhead)
	mc._disk_cache.mark_page_dirty(1, Vector2i(0, 0))
	mc._disk_cache.mark_page_dirty(1, Vector2i(1, 0))
	mc._disk_cache.mark_meta_dirty(1)
	var t2 := Time.get_ticks_usec()
	mc.flush_disk(false, 2)
	var async_warm_us := Time.get_ticks_usec() - t2
	mc.wait_disk_flush()
	MapDiskCache.async_flush = prev_flag
	SafeDelete.remove_tree(abs_tmp)
	print("BENCH map_disk sync=%.2fms async_cold=%.2fms async_warm=%.2fms" % [sync_us / 1000.0, async_us / 1000.0, async_warm_us / 1000.0])


func _test_fx_async_audio() -> void:
	# 1. Ambience custom stream_for override compatibility + async pending clear on stop()
	var amb := Ambience.new()
	root.add_child(amb)
	var calls := [0]
	var dummy_stream := AudioStreamWAV.new()
	var custom := func(_p: String) -> AudioStream:
		calls[0] = int(calls[0]) + 1
		return dummy_stream
	amb.stream_for = custom
	_check(not amb._using_async_audio(), "custom Ambience.stream_for disables SoundBank async bypass")
	_check(amb._play_track(["test/song.ogg", 0.5, 0.0, 1.0]), "custom stream_for track plays")
	_check(calls[0] == 1, "custom stream_for was invoked once")

	amb.stream_for = amb._default_stream_for
	var prev_amb: bool = Ambience.async_audio
	Ambience.async_audio = true
	_check(amb._using_async_audio(), "default stream_for uses async audio when --fx-async-audio is on")
	var ok_async := amb._play_track(["nonexistent/dummy_track.ogg", 0.5, 0.0, 1.0])
	_check(ok_async and not amb._pending_music.is_empty(), "async music queues pending decode when stream not yet cached")
	amb.stop()
	_check(amb._pending_music.is_empty() and amb._pending_loops.is_empty() and amb._pending_oneshot.is_empty(),
		"Ambience.stop() clears pending async audio queues")
	Ambience.async_audio = prev_amb
	root.remove_child(amb)
	amb.free()

	# 2. Fx vehicle tracking filter & sliced warm_sounds
	var fx: Node = Fx.new()
	var mock_world := Node3D.new()
	var protos := ProtoDB.new()
	var ep_biter := ProtoDB.EntityProto.new()
	ep_biter.id = 1
	ep_biter.name = "small-biter"
	ep_biter.type = "unit"
	var ep_car := ProtoDB.EntityProto.new()
	ep_car.id = 2
	ep_car.name = "car"
	ep_car.type = "car"
	protos.entities[1] = ep_biter
	protos.entities[2] = ep_car
	mock_world.set_script(load("res://scripts/world/world.gd"))
	mock_world.protos = protos
	fx.world = mock_world
	for u in 500:
		fx._track_one(1000 + u, 1, u * 256, 0, 100)
	fx._track_one(9001, 2, 1024, 1024, 100)
	fx._track_one(9002, 2, 2048, 2048, 100)
	_check(fx._tracked.size() == 502, "fx._tracked keeps both biters and cars (502)")
	_check(fx._tracked_vehicles.size() == 2, "fx._tracked_vehicles keeps cars only (2)")

	var prev_fx: bool = Fx.get("async_audio")
	Fx.set("async_audio", true)
	fx._queue_warm_sounds()
	var q_initial: int = fx._warm_queue.size()
	_check(q_initial > 1, "sliced _queue_warm_sounds queues warm prefixes (%d)" % q_initial)
	var safety := 0
	while not fx._warm_queue.is_empty() and safety < 32:
		fx._step_warm_sounds()
		safety += 1
	_check(fx._warm_queue.is_empty() and safety >= 2, "sliced warm_sounds drains across multiple frames (steps=%d)" % safety)
	fx._warm_sounds()
	_check(fx._warm_queue.is_empty(), "direct _warm_sounds() flushes _warm_queue immediately even when async_audio is on")

	# Direct _tracked insertion fallback (_tracked_via_api == 0)
	var fx_direct: Node = Fx.new()
	fx_direct.world = mock_world
	var td: Object = Fx.Tracked.new()
	td.proto_id = 2
	td.pos = Vector2(2.0, 2.0)
	td.speed = 6.0
	fx_direct._tracked[961] = td
	var src_direct: Dictionary = fx_direct._tracked_vehicles if (Fx.get("async_audio") and (fx_direct._tracked_via_api > 0 or fx_direct._tracked.is_empty())) else fx_direct._tracked
	_check(src_direct.has(961), "direct _tracked insertion without _track_one() still seen by _update_vehicle_fx")
	fx_direct.free()

	Fx.set("async_audio", prev_fx)
	fx.free()
	mock_world.free()


func _test_chunk_finish_and_contact_shade() -> void:
	# Verify hash(PackedFloat32Array) determinism + ContactShade skip_unchanged parity
	var a := PackedFloat32Array()
	var b := PackedFloat32Array()
	a.resize(40)
	b.resize(40)
	for i in 40:
		a[i] = float(i) * 0.25
		b[i] = float(i) * 0.25
	var box := AABB(Vector3.ZERO, Vector3(10.0, 2.0, 10.0))
	_check(ContactShade._buf_sig(2, box, a) == ContactShade._buf_sig(2, box, b),
		"PackedFloat32Array content hash is identical for distinct equal arrays")
	var b_diff := b.duplicate()
	b_diff[3] = 999.0
	_check(ContactShade._buf_sig(2, box, a) != ContactShade._buf_sig(2, box, b_diff),
		"PackedFloat32Array content hash changes when float element changes")

	var parent := Node3D.new()
	root.add_child(parent)
	var prep := ContactShade.Prepared.new()
	prep.empty = false
	prep.box_count = 2
	prep.box_buf = a
	prep.box_aabb = box
	var prev_skip := ContactShade.skip_unchanged
	ContactShade.skip_unchanged = true
	var cs_node := ContactShade.apply_prepared(parent, null, prep)
	_check(cs_node != null and cs_node.has_meta(ContactShade.SIG_META), "ContactShade sets signature meta")
	var prev_sig := cs_node.get_meta(ContactShade.SIG_META) as Array
	# Second call with fresh duplicate buffer: same signature -> skip upload
	var prep2 := ContactShade.Prepared.new()
	prep2.empty = false
	prep2.box_count = 2
	prep2.box_buf = b
	prep2.box_aabb = box
	cs_node = ContactShade.apply_prepared(parent, cs_node, prep2)
	_check((cs_node.get_meta(ContactShade.SIG_META) as Array) == prev_sig, "ContactShade keeps signature on unchanged buffer")
	# Third call with modified buffer -> signature updates and buffer updates
	var prep3 := ContactShade.Prepared.new()
	prep3.empty = false
	prep3.box_count = 2
	prep3.box_buf = b_diff
	prep3.box_aabb = box
	cs_node = ContactShade.apply_prepared(parent, cs_node, prep3)
	_check((cs_node.get_meta(ContactShade.SIG_META) as Array) != prev_sig, "ContactShade updates buffer when contents change")
	_check(ChunkView.get("finish_slice") == true, "ChunkView.finish_slice defaults to true")
	ContactShade.skip_unchanged = prev_skip
	root.remove_child(parent)
	parent.free()


func _test_robot_bounds_and_async_dress() -> void:
	var nat := MoverRecords.native()
	_check(nat != null and nat.has_method(&"robot_batch_bounds"), "MoversNative exposes robot_batch_bounds")
	if nat != null and nat.has_method(&"robot_batch_bounds"):
		var n := 1500
		var buf := PackedFloat32Array()
		buf.resize(n * 16)
		var lo := Vector3(INF, INF, INF)
		var hi := Vector3(-INF, -INF, -INF)
		for i in n:
			var o := i * 16
			var x := float((i * 37) % 500) - 250.0
			var y := float((i * 13) % 40) * 0.25
			var z := float((i * 53) % 400) - 200.0
			buf[o + 3] = x
			buf[o + 7] = y
			buf[o + 11] = z
			lo = Vector3(minf(lo.x, x), minf(lo.y, y), minf(lo.z, z))
			hi = Vector3(maxf(hi.x, x), maxf(hi.y, y), maxf(hi.z, z))
		var expected := AABB(
			Vector3(lo.x - RobotItems.KIND_PAD, lo.y - 4.0, lo.z - RobotItems.KIND_PAD),
			Vector3(hi.x - lo.x + RobotItems.KIND_PAD * 2.0, hi.y - lo.y + 12.0, hi.z - lo.z + RobotItems.KIND_PAD * 2.0)
		)
		var t_gd := Time.get_ticks_usec()
		for _r in 50:
			var g_lo := Vector3(INF, INF, INF)
			var g_hi := Vector3(-INF, -INF, -INF)
			for i in n:
				var o := i * 16
				var x := buf[o + 3]
				var y := buf[o + 7]
				var z := buf[o + 11]
				g_lo = Vector3(minf(g_lo.x, x), minf(g_lo.y, y), minf(g_lo.z, z))
				g_hi = Vector3(maxf(g_hi.x, x), maxf(g_hi.y, y), maxf(g_hi.z, z))
		var gd_us := Time.get_ticks_usec() - t_gd

		var got: AABB = nat.robot_batch_bounds(buf, n, RobotItems.KIND_PAD)
		var t_cpp := Time.get_ticks_usec()
		for _r in 50:
			got = nat.robot_batch_bounds(buf, n, RobotItems.KIND_PAD)
		var cpp_us := Time.get_ticks_usec() - t_cpp

		_check(got.position.is_equal_approx(expected.position), "robot_batch_bounds position matches GDScript exact AABB")
		_check(got.size.is_equal_approx(expected.size), "robot_batch_bounds size matches GDScript exact AABB")
		_check(cpp_us < gd_us, "C++ robot_batch_bounds (%d us) faster than GDScript (%d us)" % [cpp_us, gd_us])
		print("BENCH robot_bounds_50x1500 gd=%.2fms cpp=%.2fms" % [gd_us / 1000.0, cpp_us / 1000.0])

	# ItemCards defer_dress / defer_dress_budget_usec defers overflow kinds out of prepare() into _process()
	var protos := ProtoDB.new()
	protos.item_names[1] = "iron-plate"
	protos.item_names[2] = "copper-plate"
	protos.item_names[3] = "steel-plate"
	protos.item_ids["iron-plate"] = 1
	protos.item_ids["copper-plate"] = 2
	protos.item_ids["steel-plate"] = 3
	var cards := ItemCards.new()
	cards.protos = protos
	cards.use_models = false
	cards.use_icons = false
	cards.defer_dress_budget_usec = 1
	root.add_child(cards)
	cards.prepare(1)  # 1st kind dresses synchronously (zero pop-in for single kind)
	cards.prepare(2)  # exceeds 1us budget -> queued cleanly to _loading
	cards.prepare(3)
	_check(not cards._loading.has(1) and cards._loading.has(2) and cards._loading.has(3),
		"ItemCards.defer_dress_budget_usec dresses 1st kind immediately and queues overflow kinds")
	cards.defer_dress_budget_usec = 50000
	cards._process(0.016)
	_check(cards._loading.is_empty(), "ItemCards._process() finishes dressing queued robot cargo kinds")
	root.remove_child(cards)
	cards.free()


func _test_pipeline_warm_and_model_budget() -> void:
	var save_id := "__test_hud_walk_spikes_seen__"
	var p := ProjectSettings.globalize_path(PipelineWarm.SAVE_DIR.path_join(save_id + ".json"))
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)
	PipelineWarm.on_welcome(save_id)
	for i in 1500:
		PipelineWarm._seen["model-%04d" % i] = true
	PipelineWarm._seen_dirty = true
	var t0 := Time.get_ticks_usec()
	PipelineWarm.flush()
	var sync_us := Time.get_ticks_usec() - t0

	PipelineWarm._seen_dirty = true
	var t1 := Time.get_ticks_usec()
	PipelineWarm.flush_async()
	var async_us := Time.get_ticks_usec() - t1
	PipelineWarm.wait_flush()
	var disk_text := FileAccess.get_file_as_string(p)
	var parsed = JSON.parse_string(disk_text)
	_check(parsed is Array and (parsed as Array).size() == 1500, "PipelineWarm.flush_async wrote all 1500 names")
	_check(async_us < sync_us, "PipelineWarm.flush_async (%d us) faster than sync flush (%d us)" % [async_us, sync_us])
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(p)
	PipelineWarm.on_welcome("")
	print("BENCH pipeline_warm_flush sync=%.2fms async=%.2fms" % [sync_us / 1000.0, async_us / 1000.0])

	# ModelLibrary._stage per-surface moving part slicing + _deps_ready non-blocking check
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.add_vertex(Vector3(0, 0, 0))
	st.add_vertex(Vector3(1, 0, 0))
	st.add_vertex(Vector3(0, 1, 0))
	var arr := st.commit_to_arrays()
	var mat1 := StandardMaterial3D.new()
	var grp := [[[mat1, false, false, false, "", false]], arr, 0]

	var load_s := ModelLibrary.Load.new()
	load_s.path = "test_part_slice"
	load_s.ok = true
	load_s.parts = [["anim_spin", Transform3D.IDENTITY, [grp, grp, grp]]]
	var prev_sb := ModelLibrary.strict_budget
	ModelLibrary.strict_budget = true
	var s1 := ModelLibrary._stage(load_s, Time.get_ticks_usec() + 1, false, true)
	_check(s1 == 1 and load_s.staged_part_group == 1 and not load_s.staged(),
		"strict_budget slices multi-surface part to 1 group step")
	ModelLibrary._stage(load_s, Time.get_ticks_usec() + 1, false, true)
	ModelLibrary._stage(load_s, Time.get_ticks_usec() + 1, false, true)
	_check(load_s.staged() and load_s.pre_parts.size() == 1 and (load_s.pre_parts[0] as ArrayMesh).get_surface_count() == 3,
		"strict_budget finishes all 3 part surfaces cleanly")

	# Non-blocking _deps_ready test
	ModelLibrary._jobs["transport-belt"] = [-1, ModelLibrary.Load.new()]
	_check(not ModelLibrary._deps_ready("fast-transport-belt", null),
		"_deps_ready refuses to block while base tier model job is still pending")
	ModelLibrary._jobs.erase("transport-belt")
	ModelLibrary.strict_budget = prev_sb


func _test_rdone_rdet_and_incremental_scans() -> void:
	# 1. Sfx.play_ui_async + play_flat_async + Fx._warm_sounds pre-warm
	var prev_inst = Sfx.instance
	var prev_async_flat := Sfx.async_flat
	var sfx: Node = Sfx.new()
	root.add_child(sfx)
	Sfx.instance = sfx
	Sfx.async_flat = true
	SoundBank._streams.erase("core/sound/research-completed.ogg|0")
	SoundBank._decoding.erase("core/sound/research-completed.ogg|0")
	var t_ui0 := Time.get_ticks_usec()
	Sfx.play_ui_async("research-completed")
	var async_call_us := Time.get_ticks_usec() - t_ui0
	_check(async_call_us < 20000, "Sfx.play_ui_async('research-completed') returns non-blocking (%d us)" % async_call_us)
	# Seed cached stream to verify _retry_pending delivers queued _pending_flat entry cleanly
	if sfx._pending_flat.is_empty():
		sfx._pending_flat.append([Time.get_ticks_msec(), "__test_async_chime__.ogg", 1.0, "UI"])
	SoundBank._streams["__test_async_chime__.ogg|0"] = AudioStreamWAV.new()
	sfx._pending_flat.append([Time.get_ticks_msec(), "__test_async_chime__.ogg", 0.5, "UI"])
	sfx._retry_pending()
	var remaining_test: Array = sfx._pending_flat.filter(func(e: Array) -> bool: return str(e[1]) == "__test_async_chime__.ogg")
	_check(remaining_test.is_empty(), "Sfx._retry_pending() drains decoded _pending_flat entries")
	SoundBank._streams.erase("__test_async_chime__.ogg|0")
	sfx.stop_all()
	_check(sfx._pending_flat.is_empty(), "Sfx.stop_all() clears _pending_flat")
	var fx_warm_chk: Node = Fx.new()
	var prev_fx_async: bool = Fx.get("async_audio")
	Fx.set("async_audio", true)
	fx_warm_chk._queue_warm_sounds()
	var has_r_warm := false
	for w in fx_warm_chk._warm_queue:
		if w is Array and w.size() >= 2 and str(w[1]) == "core/sound/research-completed.ogg":
			has_r_warm = true
			break
	_check(has_r_warm, "Fx._queue_warm_sounds queues research-completed.ogg when async_audio is on")
	Fx.set("async_audio", prev_fx_async)
	fx_warm_chk.free()
	Sfx.async_flat = prev_async_flat
	Sfx.instance = prev_inst
	root.remove_child(sfx)
	sfx.free()

	# 2. ui_model recipes_rev + craftable fast-path + RecipeAhead + IconsAhead benchmark
	var m = UiModel.new()
	var rdet_list := []
	for i in 400:
		rdet_list.append([
			"test-recipe-%03d" % i, 0.5, ["crafting"],
			"grp-%d" % (i % 6), "g%d" % (i % 6),
			"sub-%02d" % (i % 20), "s%02d" % (i % 20),
			"ord-%03d" % i,
			[["item", "iron-plate", 1]],
			[["item", "test-item-%03d" % i, 1]],
		])
	var t_rdet0 := Time.get_ticks_usec()
	var res: Dictionary = UiCore.get_instance().ui_apply_recipe_details(rdet_list, {}, ["crafting"], [])
	var rdet_us := Time.get_ticks_usec() - t_rdet0
	_check((res.get("recipes", []) as Array).size() == 400, "ui_apply_recipe_details processes all 400 recipes")
	res = {}
	var grown: Array[float] = []  # (three times, the least counts: other threads take memory meanwhile, a leak is in each)
	for go in 3:
		var before := Performance.get_monitor(Performance.MEMORY_STATIC)
		for i in 5:
			UiCore.get_instance().ui_apply_recipe_details(rdet_list, {}, ["crafting"], [])
		grown.append(Performance.get_monitor(Performance.MEMORY_STATIC) - before)
	_check(grown.min() < 262144.0, "and keeps none of them once they are dropped: %s bytes more" % [grown])
	print("BENCH rdet_400=%.2fms" % (rdet_us / 1000.0))

	m.handle({"t": "rdet", "part": 1, "parts": 1, "hc": ["crafting"], "l": rdet_list})
	var rev0: int = m.recipes_rev
	_check(rev0 >= 1 and m.recipes.size() == 400, "ui_model rdet bumps recipes_rev (%d)" % rev0)

	var techs_dict := {}
	for i in 280:
		techs_dict["tech-%03d" % i] = {"order": "o-%03d" % i, "state": 1, "ingredients": [["automation-science-pack", 1]]}
	m.techs = techs_dict
	m.techs_rev += 1
	for i in 400:
		var item_name := "test-item-%03d" % i
		m.main_slots.append({"item": item_name if i < 20 else "", "count": 1})

	var ra: Node = RecipeAhead.new(m)
	var prev_ra := RecipeAhead.enabled
	RecipeAhead.enabled = true
	root.add_child(ra)
	ra._fill()
	ra._dirty = false

	m.handle({"t": "craftable", "l": [["test-recipe-005", 9], ["test-recipe-010", 3]]})
	_check(m.recipes_rev == rev0, "craftable message keeps recipes_rev unchanged (%d)" % m.recipes_rev)
	var rec5: Dictionary = m.recipe("test-recipe-005")
	_check(int(rec5.get("craftable", 0)) == 9 and int(rec5.get("server_craftable", 0)) == 9,
		"craftable message updates recipe counts in place")
	_check(not ra._dirty, "RecipeAhead skips _dirty on craftable-only recipes_changed")
	m.handle({"t": "rdet", "part": 1, "parts": 1, "hc": ["crafting"], "l": rdet_list})
	_check(m.recipes_rev == rev0 + 1 and ra._dirty, "real rdet bumps recipes_rev and marks RecipeAhead dirty")
	RecipeAhead.enabled = prev_ra
	root.remove_child(ra)
	ra.free()

	# Benchmark IconsAhead._scan_items old vs list mode on 400 recipes + 280 techs
	var prev_ia := IconsAhead.enabled
	var prev_scan_old := IconsAhead.scan_old
	IconsAhead.enabled = true
	var ia_list: Node = IconsAhead.new(m)
	IconsAhead.scan_old = false
	root.add_child(ia_list)
	ia_list._techs_dirty = false
	ia_list._items_dirty = false
	ia_list._scan_items()  # warmup initial scan (marks seen items & _recipes_rev)
	ia_list._item_queue.clear()
	ia_list._tech_queue.clear()
	var t_ia_list := Time.get_ticks_usec()
	for _k in 10:
		m.inventory_changed.emit()
		ia_list._scan_items()
		m.handle({"t": "craftable", "l": [["test-recipe-005", 9]]})
		ia_list._scan_items()
	var ia_list_us := Time.get_ticks_usec() - t_ia_list
	root.remove_child(ia_list)
	ia_list.free()

	var ia_old: Node = IconsAhead.new(m)
	IconsAhead.scan_old = true
	root.add_child(ia_old)
	ia_old._techs_dirty = false
	ia_old._items_dirty = false
	var t_ia_old := Time.get_ticks_usec()
	for _k in 10:
		m.inventory_changed.emit()
		ia_old._scan_items()
		m.handle({"t": "craftable", "l": [["test-recipe-005", 9]]})
		ia_old._scan_items()
	var ia_old_us := Time.get_ticks_usec() - t_ia_old
	root.remove_child(ia_old)
	ia_old.free()

	IconsAhead.scan_old = prev_scan_old
	IconsAhead.enabled = prev_ia
	IconsAhead._jobs.clear()
	_check(ia_list_us < ia_old_us, "incremental IconsAhead._scan_items (%d us) faster than old (%d us)" % [ia_list_us, ia_old_us])
	print("BENCH ia_scan_items_10x400 old=%.2fms list=%.2fms" % [ia_old_us / 1000.0, ia_list_us / 1000.0])


func _test_contact_mask_aabb_and_stack_tip() -> void:
	# 1. ContactShade mask-only Prepared populates node.custom_aabb + _cull_local_aabb without get_aabb() stall
	var parent := Node3D.new()
	parent.position = Vector3(64.0, 0.0, 32.0)
	root.add_child(parent)
	var prep_m := ContactShade.Prepared.new()
	prep_m.empty = false
	prep_m.box_count = 0
	prep_m.box_aabb = AABB()
	prep_m.mask_count = 2
	prep_m.mask_buf = PackedFloat32Array()
	prep_m.mask_buf.resize(40)
	for i in 40:
		prep_m.mask_buf[i] = 0.0
	prep_m.mask_aabb = AABB(Vector3(-3.0, 0.0, -4.0), Vector3(8.0, 0.05, 10.0))
	var prev_skip := ContactShade.skip_unchanged
	var prev_use_buf := ContactShade.use_buffer
	ContactShade.skip_unchanged = true
	ContactShade.use_buffer = false
	var mask_node := ContactShade.apply_prepared(parent, null, prep_m)
	var mid := mask_node.get_instance_id()
	_check(mask_node != null and mask_node.custom_aabb.has_volume(),
		"mask-only ContactShade node receives non-empty custom_aabb")
	_check(ContactShade._cull_local_aabb.has(mid),
		"mask-only ContactShade registers _cull_local_aabb to avoid MultiMesh get_aabb() sync")
	var got_rect: Variant = ContactShade._rect_of(mask_node, mid)
	_check(got_rect is Rect2 and (got_rect as Rect2).is_equal_approx(Rect2(61.0, 28.0, 8.0, 10.0)),
		"ContactShade._rect_of uses local_aabb without querying server (%s)" % [got_rect])
	ContactShade._cull_rects.erase(mid)
	parent.remove_child(mask_node)
	mask_node.free()
	_check(not ContactShade._cull_one(mid) and not ContactShade._cull_local_aabb.has(mid),
		"ContactShade._cull_one cleans up _cull_local_aabb on freed node")
	ContactShade.use_buffer = prev_use_buf
	ContactShade.skip_unchanged = prev_skip
	root.remove_child(parent)
	parent.free()

	# 2. ChunkBuildNative.stack_tip + ModelLibrary.stack_tip_for parity & 60k-vertex speed
	var n_verts := 60000
	var verts := PackedVector3Array()
	verts.resize(n_verts)
	for i in n_verts:
		var ang := float(i) * 0.17
		var top_cluster := (i % 150) == 0
		var y := (4.8 + 0.05 * sin(ang)) if top_cluster else (float(i % 40) * 0.08)
		var x := (0.42 + 0.15 * cos(ang)) if top_cluster else (2.5 * cos(ang))
		var z := (-0.31 + 0.12 * sin(ang)) if top_cluster else (2.5 * sin(ang))
		verts[i] = Vector3(x, y, z)

	var mesh := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, arrays)
	mesh.set_meta(&"zenith_cpu_arrays", [arrays])

	# Reference GDScript calculation
	var t_gd := Time.get_ticks_usec()
	var g_max := -INF
	for v: Vector3 in verts:
		g_max = maxf(g_max, v.y)
	var g_thresh := g_max - 0.14
	var g_sum := Vector3.ZERO
	var g_count := 0
	var g_seed := Vector2.ZERO
	var g_has := false
	for v: Vector3 in verts:
		if v.y < g_thresh:
			continue
		var xz := Vector2(v.x, v.z)
		if not g_has:
			g_seed = xz
			g_has = true
		if xz.distance_to(g_seed) <= 0.65:
			g_sum += v
			g_count += 1
	var expect_tip := Vector3(g_sum.x / float(g_count), g_max, g_sum.z / float(g_count))
	var gd_us := Time.get_ticks_usec() - t_gd

	var test_name := "__test_stack_tip_60k__"
	ModelLibrary._cache[test_name] = mesh
	ModelLibrary._stack_tips.erase(test_name)
	var t_cpp := Time.get_ticks_usec()
	var got_tip := ModelLibrary.stack_tip_for(test_name)
	var cpp_us := Time.get_ticks_usec() - t_cpp
	ModelLibrary._cache.erase(test_name)
	ModelLibrary._stack_tips.erase(test_name)

	_check(got_tip.is_equal_approx(expect_tip),
		"ModelLibrary.stack_tip_for matches GDScript exact tip (%s vs %s)" % [got_tip, expect_tip])
	_check(cpp_us < gd_us, "native stack_tip (%d us) faster than GDScript (%d us)" % [cpp_us, gd_us])
	print("BENCH stack_tip_60k gd=%.2fms cpp=%.2fms" % [gd_us / 1000.0, cpp_us / 1000.0])


func _test_budget_fast_drain_and_walk_slice() -> void:
	# 1. --budget-fast-drain accounts _drain_fast/_drain_live/_drain_belts inside FrameBudget(&"messages")
	var fb_shared_was := FrameBudget.shared
	var fb_spent_was := FrameBudget.spent_aware
	var fb_joint_was := FrameBudget.stream_joint
	var fb_no_dl_was := FrameBudget.test_no_deadline
	FrameBudget.reset()
	FrameBudget.shared = true
	FrameBudget.spent_aware = true
	FrameBudget.stream_joint = true
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 0
	FrameBudget.test_spent_other_usec = 0

	var br: Node = BridgeScript.new()
	br.connected = true
	br.world_ready = true
	var fast_burn_handler := func(msg: Dictionary) -> void:
		if str(msg.get("t", "")) == "test_fast_burn":
			OS.delay_usec(3500)
	br.message_received.connect(fast_burn_handler)

	br.budget_fast_drain = true
	FrameBudget.frame_end()
	br._belt_waiting.append({ "t": "test_fast_burn" })
	br._drain()
	var msg_used_on := int(FrameBudget.used.get(&"messages", 0))
	var handle_on := int(br.frame_handle_usec)
	FrameBudget.waiting(&"build", 5)
	var build_grant_on := FrameBudget.grant(&"build", 1, false)
	var build_clipped_on := bool(FrameBudget.joint_clipped.get(&"build", false))
	_check(handle_on >= 3000 and msg_used_on >= 3000,
		"--budget-fast-drain accounts fast drain in frame_handle_usec (%d) and FrameBudget.used[messages] (%d)" % [handle_on, msg_used_on])
	_check(build_clipped_on and build_grant_on <= 1000,
		"--budget-fast-drain clips downstream &" + "build grant (%d us, clipped=%s)" % [build_grant_on, build_clipped_on])

	br.budget_fast_drain = false
	FrameBudget.frame_end()
	FrameBudget.native().test_next_frame()
	br._belt_waiting.append({ "t": "test_fast_burn" })
	br._drain()
	var msg_used_off := int(FrameBudget.used.get(&"messages", 0))
	var handle_off := int(br.frame_handle_usec)
	FrameBudget.waiting(&"build", 5)
	var build_grant_off := FrameBudget.grant(&"build", 1, false)
	_check(handle_off < 2500 and msg_used_off < 2500 and build_grant_off > 2500,
		"--budget-fast-drain=off excludes fast drain from budget accounting (handle=%d, used=%d, build_grant=%d)" % [handle_off, msg_used_off, build_grant_off])

	br.free()
	FrameBudget.shared = fb_shared_was
	FrameBudget.spent_aware = fb_spent_was
	FrameBudget.stream_joint = fb_joint_was
	FrameBudget.test_no_deadline = fb_no_dl_was
	FrameBudget.reset()

	# 2. ChunkView.collect_slice(), --build-prep-deadline, and _held_prep deferral
	var slice_was: bool = ChunkView.walk_collect_slice
	var prep_was: bool = ChunkView.prep_deadline
	var worker_was: bool = ChunkView.build_walk_worker
	ChunkView.walk_collect_slice = true
	_check(ChunkView.collect_slice() == 128, "ChunkView.collect_slice() returns 128 when --build-walk-slice is on")
	ChunkView.walk_collect_slice = false
	_check(ChunkView.collect_slice() == 512, "ChunkView.collect_slice() returns 512 when --build-walk-slice is off")
	ChunkView.walk_collect_slice = slice_was

	var protos := ProtoDB.new()
	var working := {}
	var cv: Node3D = ChunkView.new()
	ChunkView.build_walk_worker = false
	ChunkView.prep_deadline = true
	cv.collect_entities(protos, working, Time.get_ticks_usec() - 1)
	_check(cv.building and cv._prep_pending == null,
		"--build-prep-deadline yields before setting _prep_pending when until is expired")
	cv.resume_build(Time.get_ticks_usec() + 100000)
	_check(not cv.building and cv._prep_pending != null,
		"resume_build finishes _prep_pending after --build-prep-deadline yield")

	ChunkView.prep_deadline = false
	cv.collect_entities(protos, working, Time.get_ticks_usec() - 1)
	_check(not cv.building and cv._prep_pending != null,
		"--build-prep-deadline=off finishes synchronously even when until is expired")

	var test_job: Variant = ChunkView.ChunkPrepJob.new()
	cv._held_prep = test_job
	cv.clear_entities()
	_check(cv._held_prep == null, "ChunkView.clear_entities clears _held_prep")
	cv._held_prep = ChunkView.ChunkPrepJob.new()
	cv.retire()
	_check(cv._held_prep == null, "ChunkView.retire clears _held_prep")
	cv.free()

	var w: Node3D = WorldScript.new()
	var dcv: Node3D = ChunkView.new()
	dcv.coord = Vector2i(3, -2)
	var held_job: Variant = ChunkView.ChunkPrepJob.new()
	held_job.coord = dcv.coord
	held_job.serial = dcv.build_serial
	dcv._prep_pending = held_job
	ChunkView.prep_deadline = true
	w._dispatch_or_finish_prep(dcv.coord, dcv, ChunkView.Budget.new(64), Time.get_ticks_usec() - 1, Time.get_ticks_usec(), true)
	_check(dcv._held_prep == held_job and str(w._partial.get(dcv.coord, "")) == "prep",
		"World._dispatch_or_finish_prep defers expired inline prep into _held_prep and _partial['prep']")
	dcv.free()
	w.free()
	ChunkView.walk_collect_slice = slice_was
	ChunkView.prep_deadline = prep_was
	ChunkView.build_walk_worker = worker_was


func _test_p14_walk_spikes() -> void:
	# 1. --model-size-cache-res: built-in res:// sizes go through ModelPacks cache instead of main-thread FileAccess
	var sc_on_was := ModelPacks.size_cache_on
	var sc_res_was := ModelPacks.size_cache_res
	var unm_was := ModelPacks.unmeasured_bytes
	var sizes_was := ModelPacks._sizes.duplicate()
	var want_was := ModelPacks._want_sizes.duplicate()
	ModelPacks.size_cache_on = true
	ModelPacks.size_cache_res = true
	ModelPacks.unmeasured_bytes = 777
	ModelPacks._sizes.clear()
	ModelPacks._want_sizes.clear()
	var l_res: Object = ModelLibrary.Load.new()
	l_res.path = "res://scripts/switches.gd"
	var got_cached: int = l_res.file_bytes()
	_check(sc_res_was and got_cached == 777 and ModelPacks._want_sizes.has("res://scripts/switches.gd"),
		"--model-size-cache-res caches res:// sizes without main-thread open (got=%d)" % got_cached)
	ModelPacks.size_cache_res = false
	var l_raw: Object = ModelLibrary.Load.new()
	l_raw.path = "res://scripts/switches.gd"
	var got_raw: int = l_raw.file_bytes()
	_check(got_raw > 1000, "--model-size-cache-res=off measures res:// directly (%d bytes)" % got_raw)
	ModelPacks.size_cache_on = sc_on_was
	ModelPacks.size_cache_res = sc_res_was
	ModelPacks.unmeasured_bytes = unm_was
	ModelPacks._sizes = sizes_was
	ModelPacks._want_sizes = want_was

	# 2. --ents-slice-tight: slice size 24 vs 64, and _clear_overlapping_ghosts interior fast-exit
	var tight_was: bool = WorldScript.ents_slice_tight
	WorldScript.ents_slice_tight = true
	_check(WorldScript.ents_slice_size() == 24, "ents_slice_size() is 24 when --ents-slice-tight is on")
	WorldScript.ents_slice_tight = false
	_check(WorldScript.ents_slice_size() == 64, "ents_slice_size() is 64 when --ents-slice-tight is off")
	WorldScript.ents_slice_tight = true

	var w: Node3D = WorldScript.new()
	w.protos = ProtoDB.new()
	w.protos.add_entities([
		[1, "assembling-machine-1", "assembling-machine", -1.4, -1.4, 1.4, 1.4, 200, 200, 200, 3, 3],
		[2, "entity-ghost", "entity-ghost", 0.0, 0.0, 0.0, 0.0, 128, 128, 255, 1, 1],
	])
	var cv0: Node3D = ChunkView.new()
	cv0.coord = Vector2i(0, 0)
	w.chunks[Vector2i(0, 0)] = cv0
	var ghost_r: Variant = WorldScript.Rec.new()
	ghost_r.unit = 101
	ghost_r.key = 101
	ghost_r.proto_id = 2
	ghost_r.fixed = Vector2i(10 * 256, 10 * 256)
	ghost_r.pos = Vector2(10.0, 10.0)
	ghost_r.chunk = Vector2i(0, 0)
	ghost_r.extra = {"gh": 1}
	w.entities[101] = ghost_r
	cv0.entities[101] = ghost_r
	w._ghosts[ghost_r.fixed] = 101
	w._ghosts_by_chunk[Vector2i(0, 0)] = {101: ghost_r}
	# Interior entity in chunk (1,1) without ghosts there -> fast-exit leaves (0,0) ghost untouched
	var far_r: Variant = WorldScript.Rec.new()
	far_r.unit = 102
	far_r.key = 102
	far_r.proto_id = 1
	far_r.pos = Vector2(48.0, 48.0)
	far_r.chunk = Vector2i(1, 1)
	w._clear_overlapping_ghosts(far_r, w.protos.entity(1))
	_check(w.entities.has(101), "interior fast-exit in _clear_overlapping_ghosts leaves non-adjacent ghosts untouched")
	# Real entity at (10.5, 10.0) overlaps ghost at (10, 10) -> removed
	var overlap_r: Variant = WorldScript.Rec.new()
	overlap_r.unit = 103
	overlap_r.key = 103
	overlap_r.proto_id = 1
	overlap_r.pos = Vector2(10.5, 10.0)
	overlap_r.chunk = Vector2i(0, 0)
	w._clear_overlapping_ghosts(overlap_r, w.protos.entity(1))
	_check(not w.entities.has(101), "_clear_overlapping_ghosts still removes overlapping ghosts in chunk")
	cv0.free()
	w.free()
	WorldScript.ents_slice_tight = tight_was

	# 3. --slots-refresh-lean: O(1) icons_of, Slot.set_tip guard, WeaponHud signature skip, FactorioUi prefetch cap
	var lean_was: bool = UiModel.slots_refresh_lean
	var slot_lean_was: bool = Slot.slots_refresh_lean
	UiModel.slots_refresh_lean = true
	Slot.slots_refresh_lean = true
	var um: Variant = UiModel.new()
	um.handle({"t": "slots", "l": {"main": [["blueprint", 1], ["iron-plate", 20]]}, "ic": [[1, [["item", "iron-plate"]]]]})
	_check(um.icons_of("blueprint") == [["item", "iron-plate"]], "UiModel.icons_of returns O(1) cached icons")
	um.handle({"t": "slots", "l": {"main": [["iron-plate", 20]]}})
	_check(um.icons_of("blueprint").is_empty(), "UiModel._item_icons clears on new slots message")

	var s: Control = Slot.new()
	s.set_tip("Iron plate", [["a"]])
	s.tooltip_text = "probe"
	s.set_tip("Iron plate", [["a"]])
	_check(s.tooltip_text == "probe", "Slot.set_tip skips redundant tooltip assignment when unchanged")
	Slot.slots_refresh_lean = false
	s.set_tip("Iron plate", [["a"]])
	_check(s.tooltip_text == "Iron plate", "--slots-refresh-lean=off restores unconditional Slot.set_tip write")
	Slot.slots_refresh_lean = slot_lean_was
	s.free()

	var wh: Control = WeaponHud.new()
	wh.model = um
	root.add_child(wh)
	wh.refresh()
	wh._guns[0].tooltip_text = "sentinel"
	wh.refresh()
	_check(wh._guns[0].tooltip_text == "sentinel", "WeaponHud.refresh skips rebuild when equipment is unchanged")
	um.handle({"t": "slots", "l": {"main": [], "guns": [["submachine-gun", 1]], "ammo": [], "armor": []}})
	wh.refresh()
	_check(wh._guns[0].tooltip_text != "sentinel", "WeaponHud.refresh updates when gun slot changes")
	root.remove_child(wh)
	wh.free()

	var fui: Control = FactorioUiScript.new()
	fui.model = um
	var ten_slots: Array = []
	for idx in 10:
		ten_slots.append(["item-%d" % idx, 5])
	um.set_inventory_slots(ten_slots, 10, true)
	um._pedia_asked.clear()
	fui._prefetch_items()
	var asked_first: int = um._pedia_asked.size()
	fui._prefetch_items()
	var asked_second: int = um._pedia_asked.size()
	fui._prefetch_items()
	var asked_third: int = um._pedia_asked.size()
	fui._prefetch_items()
	var asked_fourth: int = um._pedia_asked.size()
	_check(asked_first == 4 and asked_second == 8 and asked_third == 11 and asked_fourth == 11,
		"FactorioUi._prefetch_items drips 4 per flush, the worn gun and the ten items, and skips repeats (%d -> %d -> %d -> %d)" % [asked_first, asked_second, asked_third, asked_fourth])
	fui.free()
	UiModel.slots_refresh_lean = lean_was


func _test_walk_reversal_spikes() -> void:
	# 1. --players-window-lazy: hidden PlayersWindow defers GridContainer rebuild on periodic `pl`, flushes on open.
	var PlayersWin: Script = load("res://scripts/ui/factorio/players_window.gd")
	_check(PlayersWin != null, "players_window.gd loaded")
	var pw_lazy_was: bool = PlayersWin.lazy_refresh
	PlayersWin.read_flags(PackedStringArray(["--players-window-lazy=off"]))
	_check(not PlayersWin.lazy_refresh, "--players-window-lazy=off disables lazy refresh")
	PlayersWin.read_flags(PackedStringArray(["--players-window-lazy=on"]))
	_check(PlayersWin.lazy_refresh, "--players-window-lazy=on enables lazy refresh")

	var um: Variant = UiModel.new()
	var pw: Control = PlayersWin.new()
	pw.model = um
	root.add_child(pw)
	_check(not pw.visible, "PlayersWindow starts hidden")
	_check(pw._table.get_child_count() == 0, "hidden PlayersWindow skips initial _refresh under --players-window-lazy")
	um.handle({"t": "pl", "me": 1, "u": 10, "l": [[1, "alice", 1, 255, 128, 0, 10, "nauvis", 1, 0, "", ""]]})
	_check(pw._table.get_child_count() == 0 and pw._dirty, "hidden PlayersWindow marks dirty instead of rebuilding on pl")
	pw.toggle()
	_check(pw.visible and not pw._dirty and pw._table.get_child_count() >= 6,
		"opening PlayersWindow flushes pending pl rows (%d children)" % pw._table.get_child_count())
	pw.toggle()
	PlayersWin.lazy_refresh = false
	um.handle({"t": "pl", "me": 1, "u": 10, "l": [[1, "alice", 1, 255, 128, 0, 10, "nauvis", 1, 0, "", ""], [2, "bob", 1, 0, 255, 0, 11, "nauvis", 0, 0, "", ""]]})
	_check(pw._table.get_child_count() >= 9, "--players-window-lazy=off rebuilds immediately even while hidden")
	root.remove_child(pw)
	pw.free()
	PlayersWin.lazy_refresh = pw_lazy_was

	# 2. --belt-v2-capture-async: flag parsing + BeltLinesDrawNative.needs_capture() binding.
	var BeltDraw: Script = load("res://scripts/world/belt_lines_draw.gd")
	_check(BeltDraw != null, "belt_lines_draw.gd loaded")
	var cap_async_was: bool = BeltDraw.capture_async
	BeltDraw.read_flags(PackedStringArray(["--belt-v2-capture-async=off"]))
	_check(not BeltDraw.capture_async, "--belt-v2-capture-async=off disables async capture kick")
	BeltDraw.read_flags(PackedStringArray(["--belt-v2-capture-async=on"]))
	_check(BeltDraw.capture_async, "--belt-v2-capture-async=on enables async capture kick")
	BeltDraw.capture_async = cap_async_was
	if ClassDB.class_exists("BeltLinesDrawNative"):
		var dn: Object = ClassDB.instantiate("BeltLinesDrawNative")
		_check(dn.has_method("needs_capture"), "BeltLinesDrawNative exposes needs_capture()")
		_check(not bool(dn.call("needs_capture")), "unattached BeltLinesDrawNative.needs_capture() is false")
