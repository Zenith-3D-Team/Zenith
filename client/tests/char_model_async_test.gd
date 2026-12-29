extends SceneTree
## Behavioral tests for Row 2.1 (--char-model-async):
## - Switch registration & off/on parsing
## - Async rig gating keeps placeholder/existing rig visible while loading or pipeline-warming
## - Mid-load set_armor() cancels/supersedes safely with zero null avatar or leaked orphan nodes
## - --char-model-async=off restores exact legacy synchronous path
## - CharacterGltf off-main-thread JobPool parse + companion PNG read, main-thread finish, cancel & _exit_tree cleanup
## - Join pre-queue (Avatar.preload_model_names + PipelineWarm.preload_models)
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/char_model_async_test.gd

const Avatar := preload("res://scripts/player/avatar.gd")
const CharacterGltf := preload("res://scripts/player/character_gltf.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const RenderReads := preload("res://scripts/world/render_reads.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const Switches := preload("res://scripts/switches.gd")
const TestEnv := preload("res://tests/test_env.gd")
const Paths := preload("res://scripts/menu/paths.gd")
const AddonSources := preload("res://tests/addon_sources.gd")

var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	call_deferred("_run")


func _clear_model_cache(names: Array[String]) -> void:
	for n: String in names:
		ModelLibrary._cache.erase(n)
		ModelLibrary._parts.erase(n)
		ModelLibrary._tops.erase(n)
		if ModelLibrary._jobs.has(n):
			var entry: Array = ModelLibrary._jobs[n]
			if int(entry[0]) >= 0:
				JobPool.finish(int(entry[0]))
			ModelLibrary._jobs.erase(n)
			ModelLibrary._job_order.erase(n)


func _pump_until(pred: Callable, timeout_msec := 12000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_msec
	while Time.get_ticks_msec() < deadline:
		JobPool.pump(0)
		ModelLibrary.poll()
		PipelineWarm.poll()
		if bool(pred.call()):
			return true
		await process_frame
	JobPool.pump(0)
	ModelLibrary.poll()
	PipelineWarm.poll()
	return bool(pred.call())


func _make_gltf_fixture(dir: String) -> String:
	DirAccess.make_dir_recursive_absolute(dir)
	var src := FileAccess.get_file_as_bytes("res://tests/fixtures/baked_box.glb")
	var end := 20 + src.decode_u32(12)
	var doc: Dictionary = JSON.parse_string(src.slice(20, end).get_string_from_utf8())
	doc.buffers[0].uri = "data:application/octet-stream;base64," + Marshalls.raw_to_base64(src.slice(end + 8))
	if not doc.has("materials") or (doc["materials"] as Array).is_empty():
		doc["materials"] = [{"name": "suit_base", "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.8, 0.8, 1.0]}}]
	for mesh_entry: Variant in doc.get("meshes", []):
		if mesh_entry is Dictionary:
			for prim: Variant in (mesh_entry as Dictionary).get("primitives", []):
				if prim is Dictionary and not (prim as Dictionary).has("material"):
					(prim as Dictionary)["material"] = 0
	var clip: Dictionary = doc.animations[0]
	doc.animations = []
	for key in ["Idle1", "Movement_Forwards", "Mining"]:
		var action := clip.duplicate(true)
		action.name = key
		doc.animations.append(action)
	var path := dir.path_join("character.gltf")
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(doc))
	f.close()
	# Companion mask PNG so async Image.load_from_file + main-thread ImageTexture upload is exercised.
	var mask_img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	mask_img.fill(Color(1.0, 0.0, 0.0, 1.0))
	mask_img.save_png(dir.path_join("char_level_0_Mask.png"))
	var pf := FileAccess.open(dir.path_join("pack.json"), FileAccess.WRITE)
	pf.store_string(JSON.stringify({"name": "CharAsyncFixture"}))
	pf.close()
	return path


func _run() -> void:
	TestEnv.isolate("char-model-async-test")
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([])

	# 1. Switch registration & default/off parsing
	check(Switches.is_known("--char-model-async"), "--char-model-async is registered in Switches.REGISTRY")
	check(Switches.on_in(PackedStringArray(), "--char-model-async"), "--char-model-async defaults to on")
	check(not Switches.on_in(PackedStringArray(["--char-model-async=off"]), "--char-model-async"),
		"--char-model-async=off parses to false")

	# 2. Join pre-queue names
	var preload_names := Avatar.preload_model_names()
	for expected: String in ["character", "character-armor-2", "character-armor-3", "character-mech-armor"]:
		check(preload_names.has(expected), "Avatar.preload_model_names includes %s" % expected)

	# 3. Async rig gating: keeps placeholder visible until ModelLibrary finishes, then swaps cleanly
	var orig_async := Avatar.char_model_async
	Avatar.char_model_async = true
	var char_models: Array[String] = ["character", "character-armor-2", "character-armor-3", "character-mech-armor"]
	_clear_model_cache(char_models)

	var av := Avatar.new()
	av.async_load = true
	root.add_child(av)
	check(not av._body.is_empty() and av._rig == null and av._gltf == null and av.has_pending_model(),
		"cold async avatar keeps placeholder visible while character model loads off-thread")
	check(ModelLibrary.pending_count() > 0, "async avatar queued character model into ModelLibrary worker pool")

	var fallbacks_before := int(RenderReads.fallbacks["arrays"])
	var wait_av := func() -> bool:
		av._process(1.0 / 60.0)
		return not av.has_pending_model()
	var done_char := await _pump_until(wait_av)
	check(done_char and av._rig != null and av._rig.get_parent() == av and av.look == "character"
		and av._body.size() == 1 and av._body[0] == av._rig and av._body_at.size() == 1,
		"async avatar swaps cleanly from placeholder to character rig once ready")
	check(int(RenderReads.fallbacks["arrays"]) == fallbacks_before,
		"_own_copy reads CPU arrays via RenderReads without GPU fallback (%d -> %d)" % [fallbacks_before, int(RenderReads.fallbacks["arrays"])])

	# Verify _own_copy preserves the surface format warmed by PipelineWarm
	var src_mesh := ModelLibrary.mesh_for("character") as ArrayMesh
	var copy_mesh := av._rig.multimesh.mesh as ArrayMesh
	var formats_match := src_mesh != null and copy_mesh != null and src_mesh.get_surface_count() == copy_mesh.get_surface_count()
	if formats_match:
		for si in src_mesh.get_surface_count():
			if src_mesh.surface_get_format(si) != copy_mesh.surface_get_format(si):
				formats_match = false
	check(formats_match, "_own_copy matches ModelLibrary surface format so PipelineWarm keys hit")

	# 4. PipelineWarm.mesh_ready gating + PipelineWarm.preload_models blocking warmup
	var pw_enabled_was := PipelineWarm.enabled
	var pw_hold_was := PipelineWarm.hold_msec
	var pw_known_was := PipelineWarm._known.duplicate()
	var pw_ready_was := PipelineWarm._ready.duplicate()
	var pw_models_was := PipelineWarm._models.duplicate()
	var pw_extras_was := PipelineWarm._extras.duplicate()
	var pw_wait_was := PipelineWarm._extras_wait.duplicate()
	var pw_seen_was := PipelineWarm._seen_mesh.duplicate()

	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._models.clear()
	PipelineWarm._extras.clear()
	PipelineWarm._extras_wait.clear()
	PipelineWarm._seen_mesh.clear()
	PipelineWarm.enabled = true
	PipelineWarm.hold_msec = 40
	var pw_holder := Node3D.new()
	root.add_child(pw_holder)
	PipelineWarm.attach(pw_holder)

	# Pre-load character-mech-armor in ModelLibrary so ONLY PipelineWarm gates set_armor
	ModelLibrary.ready("character-mech-armor")
	var mech_parsed := await _pump_until(func() -> bool: return ModelLibrary.ready("character-mech-armor"))
	check(mech_parsed, "character-mech-armor finished worker parse for PipelineWarm gating test")
	var plain_rig: MultiMeshInstance3D = av._rig
	av.set_armor("mech-armor")
	check(av.has_pending_model() and av._rig == plain_rig and av.look == "character"
		and PipelineWarm.blocking_pending_count() > 0,
		"PipelineWarm.mesh_ready holds mech swap while pipeline compiles and keeps existing rig visible")
	var mech_swapped := await _pump_until(wait_av)
	check(mech_swapped and av.is_mech() and av._rig != null and av._rig != plain_rig and av.look == "character-mech-armor",
		"avatar swaps cleanly to mech rig once PipelineWarm finishes")

	# Also test PipelineWarm.preload_models with blocking=true on character-armor-2
	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._preload.clear()
	PipelineWarm._preload_warm.clear()
	PipelineWarm._preload_blocking.clear()
	PipelineWarm.preload_models(["character-armor-2"], true)
	check(PipelineWarm.has_preloads(), "PipelineWarm.preload_models registers pending preload")
	var wait_pre := func() -> bool:
		return not PipelineWarm.has_preloads() and PipelineWarm.blocking_pending_count() == 0
	var pre_warmed := await _pump_until(wait_pre)
	check(pre_warmed and ModelLibrary.ready("character-armor-2"),
		"PipelineWarm.preload_models parses and warms character-armor-2 cleanly")

	# Restore PipelineWarm state
	PipelineWarm.attach(pw_holder)
	pw_holder.queue_free()
	PipelineWarm._known = pw_known_was
	PipelineWarm._ready = pw_ready_was
	PipelineWarm._models = pw_models_was
	PipelineWarm._extras = pw_extras_was
	PipelineWarm._extras_wait = pw_wait_was
	PipelineWarm._seen_mesh = pw_seen_was
	PipelineWarm.enabled = pw_enabled_was
	PipelineWarm.hold_msec = pw_hold_was
	await process_frame

	# 5. Mid-load armor swap cancellation/superseding & zero orphan leaks
	var orphans_before := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	av.set_armor("")
	await _pump_until(wait_av)
	_clear_model_cache(["character-armor-2", "character-armor-3", "character-mech-armor"])
	var rig_before_swap: MultiMeshInstance3D = av._rig
	av.set_armor("heavy-armor")
	var body_ok_1 := not av._body.is_empty() and av._rig == rig_before_swap and av.has_pending_model()
	av.set_armor("mech-armor")
	var body_ok_2 := not av._body.is_empty() and av._rig == rig_before_swap and av._pending_rig_model == "character-mech-armor"
	av.set_armor("power-armor")
	var body_ok_3 := not av._body.is_empty() and av._rig == rig_before_swap and av._pending_rig_model == "character-armor-3"
	check(body_ok_1 and body_ok_2 and body_ok_3,
		"rapid mid-load set_armor supersedes pending target cleanly while keeping existing rig visible")
	var settled_power := await _pump_until(wait_av)
	check(settled_power and av.look == "character-armor-3" and not av.is_mech() and av._rig != null,
		"superseded mid-load armor swap lands cleanly on final target character-armor-3")

	# Swap away then swap back to current look mid-load -> cancels pending, preserves existing rig node
	_clear_model_cache(["character-mech-armor"])
	var power_rig: MultiMeshInstance3D = av._rig
	av.set_armor("mech-armor")
	var started_mech := av.has_pending_model()
	av.set_armor("power-armor")
	check(started_mech and not av.has_pending_model() and av._rig == power_rig and av.look == "character-armor-3",
		"switching back to current armor mid-load cancels pending load without rebuilding rig")
	av.queue_free()
	await process_frame

	# 6. --char-model-async=off restores exact legacy synchronous path
	_clear_model_cache(["character", "character-mech-armor"])
	Avatar.char_model_async = false
	var sync_av := Avatar.new()
	sync_av.async_load = true
	root.add_child(sync_av)
	check(sync_av._rig != null and not sync_av.has_pending_model() and sync_av.look == "character",
		"--char-model-async=off builds character rig synchronously on _ready()")
	sync_av.set_armor("mech-armor")
	check(sync_av.is_mech() and sync_av._rig != null and not sync_av.has_pending_model()
		and sync_av.look == "character-mech-armor",
		"--char-model-async=off swaps to mech-armor synchronously in set_armor()")
	sync_av.queue_free()
	Avatar.char_model_async = true
	await process_frame

	# 7. CharacterGltf off-main-thread JobPool load, companion PNG texture, cancel & _exit_tree cleanup
	var fixture_dir := ProjectSettings.globalize_path("user://char-async-fixture")
	var gltf_path := _make_gltf_fixture(fixture_dir)
	check(CharacterGltf.is_gltf_character(gltf_path), "fixture glTF recognised as rigged character")

	var gltf := CharacterGltf.new()
	root.add_child(gltf)
	check(gltf.start_async_load(gltf_path, "", "") and gltf.is_async_loading(),
		"CharacterGltf.start_async_load queues JobPool worker task")
	var wait_gltf_ready := func() -> bool:
		return gltf.poll_async_load() != CharacterGltf.LOAD_PENDING
	var gltf_done := await _pump_until(wait_gltf_ready)
	var gltf_state := gltf.poll_async_load()
	check(gltf_done and gltf_state == CharacterGltf.LOAD_READY,
		"CharacterGltf worker parse finishes with LOAD_READY (got %d)" % gltf_state)
	var finished_ok := gltf.finish_async_load()
	check(finished_ok and not gltf.is_async_loading() and gltf._skeleton != null and gltf._anim_player != null,
		"CharacterGltf.finish_async_load builds scene on main thread with Skeleton3D + AnimationPlayer")
	check(gltf._masked_mats.size() >= 1 and gltf._masked_mats[0].get_shader_parameter("mask_tex") != null,
		"CharacterGltf async worker loaded companion PNG mask and main thread bound ImageTexture")
	gltf.queue_free()

	# Mid-load cancel and _exit_tree cleanup (repeated cycles to confirm zero node/ObjectDB leak)
	var nodes_before_cycles := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	for _c in 6:
		var gltf_cancel := CharacterGltf.new()
		root.add_child(gltf_cancel)
		gltf_cancel.start_async_load(gltf_path, "", "")
		gltf_cancel.cancel_async_load()
		if gltf_cancel.is_async_loading():
			check(false, "cancel_async_load clears active job state")
		gltf_cancel.start_async_load(gltf_path, "", "")
		gltf_cancel.queue_free()
	await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	for _i in 3:
		JobPool.pump(0)
		await process_frame
	var nodes_after_cycles := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	check(nodes_after_cycles <= nodes_before_cycles,
		"repeated CharacterGltf mid-load cancel + _exit_tree cleanup leaks zero nodes (%d -> %d)" % [nodes_before_cycles, nodes_after_cycles])

	# 8. Full Avatar + CharacterGltf async lifecycle, pack-version swap & mid-load armor transitions
	ModelPacks.configure("", [], [], fixture_dir, true)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(["character", "character-mech-armor"])

	var gav := Avatar.new()
	gav.async_load = true
	root.add_child(gav)
	var wait_gav := func() -> bool:
		gav._process(1.0 / 60.0)
		return not gav.has_pending_model()
	check(not gav._body.is_empty() and gav._gltf == null and gav._rig == null
		and gav.has_pending_model() and gav._pending_kind == "gltf",
		"Avatar with glTF pack keeps placeholder visible while CharacterGltf loads off-thread")
	var pending_ref := gav._pending_gltf
	gav.set_armor("heavy-armor")
	check(gav._pending_kind == "gltf" and gav._pending_gltf == pending_ref,
		"mid-load non-mech armor swap reuses in-flight CharacterGltf job")
	gav.set_armor("mech-armor")
	check(not gav._body.is_empty() and gav._pending_gltf == null and gav._pending_kind != "gltf",
		"mid-load mech-armor swap cancels pending CharacterGltf safely without empty avatar")
	var gav_mech := await _pump_until(wait_gav)
	check(gav_mech and gav.is_mech() and gav._rig != null and gav._gltf == null,
		"Avatar finishes transition from cancelled glTF to mech rig")
	var mech_rig_node := gav._rig
	gav.set_armor("")
	check(gav._rig == mech_rig_node and gav.has_pending_model() and gav._pending_kind == "gltf",
		"unequipping mech-armor keeps mech rig visible while CharacterGltf loads off-thread")
	var gav_gltf := await _pump_until(wait_gav)
	check(gav_gltf and gav._gltf != null and gav._rig == null and not gav.is_mech() and gav._body.size() == 1,
		"Avatar swaps cleanly from mech rig to CharacterGltf once worker finishes")

	# Pack change mid-play (_packs_version): disabling glTF pack keeps glTF visible until Wube rig is ready
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(["character"])
	var prev_gltf := gav._gltf
	gav._process(1.0 / 60.0)
	check(gav._gltf == prev_gltf and gav.has_pending_model() and gav._pending_kind == "rig",
		"_packs_version change keeps existing CharacterGltf visible while Wube rig loads off-thread")
	var pack_swapped := await _pump_until(wait_gav)
	check(pack_swapped and gav._rig != null and gav._gltf == null and gav.look == "character",
		"_packs_version async rebuild swaps cleanly from CharacterGltf to Wube rig")

	# Queue another async swap and free avatar mid-load to prove _exit_tree cleans up with zero orphans
	_clear_model_cache(["character-mech-armor"])
	gav.set_armor("mech-armor")
	gav.queue_free()

	# Drain JobPool and pending queue_frees, verify zero orphan node leaks
	await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	for _i in 3:
		JobPool.pump(0)
		await process_frame
	var orphans_after := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	check(orphans_after <= orphans_before,
		"zero leaked orphan nodes after async loads, mid-load cancellations, and teardown (%d -> %d)" % [orphans_before, orphans_after])

	# 9. Real Zenith.zip Vasillo character async load (character + pickaxe + pistol + companion masks)
	var zip_path := Paths.repo_dir().path_join("models/Zenith.zip")
	if not FileAccess.file_exists(zip_path):
		zip_path = AddonSources.main_checkout().path_join("models/Zenith.zip")
	if FileAccess.file_exists(zip_path):
		var zr := ZIPReader.new()
		if zr.open(zip_path) == OK:
			var files := zr.get_files()
			var zdir := ProjectSettings.globalize_path("user://zenith-char-async/character")
			DirAccess.make_dir_recursive_absolute(zdir)
			var wanted := ["character/character.glb", "character/character-pickaxe.glb",
				"character/character-pistol.glb", "character/char_level_0_Mask.png", "character/level_1_mask.png"]
			for extra: String in ["armour_mask", "light_mask", "power_mask", "power_base", "power_suit_mask", "power_suit_base"]:
				var ep := "character/%s.png" % extra
				if files.has(ep):
					wanted.append(ep)
			for ep: String in ["character/Armour_Mask.webp", "character/character-smg.glb"]:
				if files.has(ep):
					wanted.append(ep)
			var extracted := 0
			for wf: String in wanted:
				if not files.has(wf):
					continue
				var wf_out := FileAccess.open(zdir.path_join(wf.get_file()), FileAccess.WRITE)
				if wf_out != null:
					wf_out.store_buffer(zr.read_file(wf))
					wf_out.close()
					extracted += 1
			zr.close()
			if extracted == wanted.size():
				var zgltf := CharacterGltf.new()
				root.add_child(zgltf)
				var zchar := zdir.path_join("character.glb")
				var zpick := zdir.path_join("character-pickaxe.glb")
				var zpist := zdir.path_join("character-pistol.glb")
				var zsmg := zdir.path_join("character-smg.glb") if files.has("character/character-smg.glb") else ""
				check(zgltf.start_async_load(zchar, zpick, zpist, zsmg), "Zenith.zip CharacterGltf.start_async_load succeeds")
				var wait_z := func() -> bool:
					return zgltf.poll_async_load() != CharacterGltf.LOAD_PENDING
				var z_done := await _pump_until(wait_z, 15000)
				check(z_done and zgltf.poll_async_load() == CharacterGltf.LOAD_READY and zgltf.finish_async_load(),
					"Zenith.zip CharacterGltf async load + main-thread finish succeeds")
				check(zgltf._skeleton != null and zgltf._skeleton.get_bone_count() >= 55
					and zgltf._pickaxe_node != null and zgltf._pistol_node != null and zgltf._masked_mats.size() >= 2,
					"Zenith.zip CharacterGltf async load binds skeleton, pickaxe, pistol and companion masks")
				check((zgltf._smg_node != null) == (zsmg != ""), "Zenith.zip async load brings the submachine gun")
				zgltf.queue_free()
				await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
				await process_frame

				# 9b. Real Zenith.zip async Avatar mid-load set_char_color + set_armor tinting
				var zpack_root := ProjectSettings.globalize_path("user://zenith-char-async")
				var zpf := FileAccess.open(zpack_root.path_join("pack.json"), FileAccess.WRITE)
				if zpf != null:
					zpf.store_string(JSON.stringify({"name": "ZenithCharAsyncPack"}))
					zpf.close()
				ModelPacks.configure("", [], [], zpack_root, true)
				ModelPacks.wait()
				ModelLibrary.choices_changed([])
				_clear_model_cache(char_models)
				var zav := Avatar.new()
				zav.async_load = true
				root.add_child(zav)
				var z_tint := Color(0.18, 0.82, 0.94, 1.0)
				zav.set_char_color(z_tint)
				zav.set_armor("power-armor")
				var wait_zav := func() -> bool:
					zav._process(1.0 / 60.0)
					return not zav.has_pending_model()
				var zav_ok := await _pump_until(wait_zav, 15000)
				var z_tint_ok := zav_ok and zav._gltf != null and not zav._gltf._masked_mats.is_empty()
				if z_tint_ok:
					for sm: ShaderMaterial in zav._gltf._masked_mats:
						var mc: Variant = sm.get_shader_parameter("char_color")
						if not (mc is Color and (mc as Color).is_equal_approx(z_tint)):
							z_tint_ok = false
							break
				var z_armor_vis_ok := zav._gltf != null and zav._gltf._armor_on and zav.look == "character-armor-3"
				if z_armor_vis_ok:
					for mi: MeshInstance3D in zav._gltf._armor_meshes:
						if mi.name.to_lower() == "zenith_level_3_armour" and not mi.visible:
							z_armor_vis_ok = false
				check(z_tint_ok and z_armor_vis_ok,
					"Zenith.zip async Avatar preserves mid-load set_char_color tint across all armor shells and activates power-armor")
				zav.set_armor("light-armor")
				var z_tint_after_swap := zav._gltf != null and not zav._gltf._masked_mats.is_empty()
				if z_tint_after_swap:
					for sm: ShaderMaterial in zav._gltf._masked_mats:
						var mc2: Variant = sm.get_shader_parameter("char_color")
						if not (mc2 is Color and (mc2 as Color).is_equal_approx(z_tint)):
							z_tint_after_swap = false
							break
				check(z_tint_after_swap, "Zenith.zip async Avatar keeps armor color tint across subsequent armor swaps")
				zav.queue_free()
				await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
				await process_frame

	# 10. Failed / missing / corrupt character models and --no-custom-models never deadlock WorldMirror.join_left() or Avatar
	var WorldMirror: Script = load("res://scripts/world/world.gd")
	var ChunkView: Script = load("res://scripts/world/chunk_view.gd")
	var make_drawn_world := func() -> Node3D:
		var w: Node3D = WorldMirror.new()
		root.add_child(w)
		var rings: int = int(WorldMirror.JOIN_RINGS)
		for dy in range(-rings, rings + 1):
			for dx in range(-rings, rings + 1):
				var cv: Node3D = ChunkView.new()
				cv.loaded = true
				w.chunks[Vector2i(dx, dy)] = cv
				w.add_child(cv)
		return w
	var all_builtins_off := [ModelPacks.FUE5_ID, ModelPacks.WUBE3DP_ID, ModelPacks.LAST_ID, ModelPacks.FACTORIO_ID]

	# 10a. Missing character models (all packs disabled)
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], all_builtins_off, "", false, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	var w_miss: Node3D = make_drawn_world.call()
	w_miss.call("_prequeue_character_models")
	var av_miss := Avatar.new()
	av_miss.world = w_miss
	root.add_child(av_miss)
	var wait_miss := func() -> bool:
		av_miss._process(1.0 / 60.0)
		return int(w_miss.call("join_left")) == 0 and not av_miss.has_pending_model()
	var miss_done := await _pump_until(wait_miss, 6000)
	check(miss_done and not av_miss._body.is_empty() and av_miss._rig == null and av_miss._gltf == null,
		"missing character models (all packs disabled) resolve WorldMirror.join_left() == 0 and placeholder fallback without deadlock")
	av_miss.queue_free()
	w_miss.queue_free()
	await process_frame

	# 10b. Corrupt character.glb (garbage bytes, not recognized by is_gltf_character)
	var corrupt_glb_dir := ProjectSettings.globalize_path("user://char-corrupt-glb")
	DirAccess.make_dir_recursive_absolute(corrupt_glb_dir)
	var cg := FileAccess.open(corrupt_glb_dir.path_join("character.glb"), FileAccess.WRITE)
	cg.store_buffer(PackedByteArray([0x47, 0x4C, 0x54, 0x46, 0x00, 0xFF, 0x13, 0x37]))
	cg.close()
	var cgp := FileAccess.open(corrupt_glb_dir.path_join("pack.json"), FileAccess.WRITE)
	cgp.store_string(JSON.stringify({"name": "CorruptGlbPack"}))
	cgp.close()
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], all_builtins_off, corrupt_glb_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	var w_cglb: Node3D = make_drawn_world.call()
	w_cglb.call("_prequeue_character_models")
	var av_cglb := Avatar.new()
	av_cglb.world = w_cglb
	root.add_child(av_cglb)
	var wait_cglb := func() -> bool:
		av_cglb._process(1.0 / 60.0)
		return int(w_cglb.call("join_left")) == 0 and not av_cglb.has_pending_model()
	var cglb_done := await _pump_until(wait_cglb, 6000)
	check(cglb_done and not av_cglb._body.is_empty() and av_cglb._rig == null and av_cglb._gltf == null,
		"corrupt character.glb resolves WorldMirror.join_left() == 0 and placeholder fallback without deadlock")
	av_cglb.queue_free()
	w_cglb.queue_free()
	await process_frame

	# 10c. Corrupt character.gltf that passes is_gltf_character() (has skins+animations JSON) but fails append_from_file()
	var corrupt_gltf_dir := ProjectSettings.globalize_path("user://char-corrupt-gltf")
	DirAccess.make_dir_recursive_absolute(corrupt_gltf_dir)
	var cgt := FileAccess.open(corrupt_gltf_dir.path_join("character.gltf"), FileAccess.WRITE)
	cgt.store_string(JSON.stringify({
		"asset": {"version": "2.0"},
		"buffers": [{"uri": "missing_nonexistent.bin", "byteLength": 64}],
		"skins": [{"joints": [0]}],
		"animations": [{"name": "Idle1", "channels": [], "samplers": []}],
		"nodes": [{"name": "Root"}],
		"scenes": [{"nodes": [0]}],
		"scene": 0,
	}))
	cgt.close()
	var cgtp := FileAccess.open(corrupt_gltf_dir.path_join("pack.json"), FileAccess.WRITE)
	cgtp.store_string(JSON.stringify({"name": "CorruptGltfPack"}))
	cgtp.close()
	check(CharacterGltf.is_gltf_character(corrupt_gltf_dir.path_join("character.gltf")),
		"corrupt glTF fixture triggers is_gltf_character() async CharacterGltf path")
	var orphans_corrupt_before := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	# With built-in Wube3DP enabled: failed async CharacterGltf falls back cleanly to Wube3DP rig and join_left() == 0
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], corrupt_gltf_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	_clear_model_cache(["character@" + ModelPacks.WUBE3DP_ID])
	var w_cgltf_fb: Node3D = make_drawn_world.call()
	w_cgltf_fb.call("_prequeue_character_models")
	var av_cgltf_fb := Avatar.new()
	av_cgltf_fb.world = w_cgltf_fb
	root.add_child(av_cgltf_fb)
	var wait_cgltf_fb := func() -> bool:
		av_cgltf_fb._process(1.0 / 60.0)
		return int(w_cgltf_fb.call("join_left")) == 0 and not av_cgltf_fb.has_pending_model()
	var cgltf_fb_done := await _pump_until(wait_cgltf_fb, 10000)
	check(cgltf_fb_done and av_cgltf_fb._gltf == null and av_cgltf_fb._rig != null and av_cgltf_fb.look == "character",
		"corrupt glTF character falls back cleanly to Wube3DP rig and resolves join_left() == 0")
	av_cgltf_fb.queue_free()
	w_cgltf_fb.queue_free()
	await process_frame

	# With ALL built-in packs disabled: failed async CharacterGltf falls back cleanly to placeholder and join_left() == 0
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], all_builtins_off, corrupt_gltf_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	_clear_model_cache(["character@" + ModelPacks.WUBE3DP_ID])
	var w_cgltf_none: Node3D = make_drawn_world.call()
	w_cgltf_none.call("_prequeue_character_models")
	var av_cgltf_none := Avatar.new()
	av_cgltf_none.world = w_cgltf_none
	root.add_child(av_cgltf_none)
	var wait_cgltf_none := func() -> bool:
		av_cgltf_none._process(1.0 / 60.0)
		return int(w_cgltf_none.call("join_left")) == 0 and not av_cgltf_none.has_pending_model()
	var cgltf_none_done := await _pump_until(wait_cgltf_none, 10000)
	check(cgltf_none_done and av_cgltf_none._gltf == null and av_cgltf_none._rig == null and not av_cgltf_none._body.is_empty(),
		"corrupt glTF character with all built-ins disabled falls back to placeholder and resolves join_left() == 0")
	av_cgltf_none.queue_free()
	w_cgltf_none.queue_free()

	# 10d. Valid glTF that parses (LOAD_READY) but lacks Skeleton3D/AnimationPlayer (finish_async_load returns false, zero orphan leak)
	var noskel_dir := ProjectSettings.globalize_path("user://char-noskel-gltf")
	DirAccess.make_dir_recursive_absolute(noskel_dir)
	var plain_path := noskel_dir.path_join("plain.gltf")
	var pf_plain := FileAccess.open(plain_path, FileAccess.WRITE)
	pf_plain.store_string(JSON.stringify({
		"asset": {"version": "2.0"},
		"nodes": [{"name": "EmptyNode"}],
		"scenes": [{"nodes": [0]}],
		"scene": 0,
	}))
	pf_plain.close()
	var ns_gltf := CharacterGltf.new()
	check(ns_gltf.start_async_load(plain_path, gltf_path, gltf_path), "no-skeleton glTF starts async load with attachments")
	await _pump_until(func() -> bool: return ns_gltf.poll_async_load() != CharacterGltf.LOAD_PENDING, 6000)
	check(ns_gltf.poll_async_load() == CharacterGltf.LOAD_READY and not ns_gltf.finish_async_load(),
		"glTF missing Skeleton3D/AnimationPlayer returns LOAD_READY then false in finish_async_load() without leaking attachments")
	ns_gltf.free()

	# Invalid empty-joints skin passes is_gltf_character() JSON check, fails SkinTool on worker -> Avatar falls back cleanly
	var ns_path := noskel_dir.path_join("character.gltf")
	var ns := FileAccess.open(ns_path, FileAccess.WRITE)
	ns.store_string(JSON.stringify({
		"asset": {"version": "2.0"},
		"nodes": [{"name": "EmptyNode"}],
		"scenes": [{"nodes": [0]}],
		"scene": 0,
		"skins": [{"joints": []}],
		"animations": [{"name": "Idle1", "channels": [], "samplers": []}],
	}))
	ns.close()
	var nsp := FileAccess.open(noskel_dir.path_join("pack.json"), FileAccess.WRITE)
	nsp.store_string(JSON.stringify({"name": "NoSkelPack"}))
	nsp.close()
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], all_builtins_off, noskel_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	var av_noskel := Avatar.new()
	av_noskel.async_load = true
	root.add_child(av_noskel)
	var wait_noskel := func() -> bool:
		av_noskel._process(1.0 / 60.0)
		return not av_noskel.has_pending_model()
	var noskel_done := await _pump_until(wait_noskel, 6000)
	check(noskel_done and av_noskel._gltf == null and not av_noskel._body.is_empty(),
		"empty-joints skin glTF fails worker parse without deadlock and keeps placeholder")
	av_noskel.queue_free()
	await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	for _i in 3:
		JobPool.pump(0)
		await process_frame
	var orphans_corrupt_after := int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	check(orphans_corrupt_after <= orphans_corrupt_before,
		"corrupt/invalid character fallbacks leak zero orphan nodes (%d -> %d)" % [orphans_corrupt_before, orphans_corrupt_after])

	# 10e. --no-custom-models equivalent (use_folder=false, built-ins only) + PipelineWarm enabled resolves join_left() == 0
	var pw_en2 := PipelineWarm.enabled
	var pw_hold2 := PipelineWarm.hold_msec
	var pw_known2 := PipelineWarm._known.duplicate()
	var pw_ready2 := PipelineWarm._ready.duplicate()
	var pw_models2 := PipelineWarm._models.duplicate()
	var pw_extras2 := PipelineWarm._extras.duplicate()
	var pw_wait2 := PipelineWarm._extras_wait.duplicate()
	var pw_seen2 := PipelineWarm._seen_mesh.duplicate()
	PipelineWarm._known.clear()
	PipelineWarm._ready.clear()
	PipelineWarm._models.clear()
	PipelineWarm._extras.clear()
	PipelineWarm._extras_wait.clear()
	PipelineWarm._seen_mesh.clear()
	PipelineWarm.enabled = true
	PipelineWarm.hold_msec = 20
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], "", false, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	var w_nocust: Node3D = make_drawn_world.call()
	w_nocust.call("_prequeue_character_models")
	var av_nocust := Avatar.new()
	av_nocust.world = w_nocust
	root.add_child(av_nocust)
	var left_initial: int = int(w_nocust.call("join_left")) + (1 if av_nocust.has_pending_model() else 0)
	var wait_nocust := func() -> bool:
		av_nocust._process(1.0 / 60.0)
		return int(w_nocust.call("join_left")) == 0 and not av_nocust.has_pending_model()
	var nocust_done := await _pump_until(wait_nocust, 10000)
	check(left_initial > 0 and nocust_done and av_nocust._rig != null and av_nocust.look == "character",
		"--no-custom-models join pre-queue + PipelineWarm starts > 0 (%d) and resolves cleanly to 0" % left_initial)
	av_nocust.queue_free()
	w_nocust.queue_free()
	PipelineWarm._known = pw_known2
	PipelineWarm._ready = pw_ready2
	PipelineWarm._models = pw_models2
	PipelineWarm._extras = pw_extras2
	PipelineWarm._extras_wait = pw_wait2
	PipelineWarm._seen_mesh = pw_seen2
	PipelineWarm.enabled = pw_en2
	PipelineWarm.hold_msec = pw_hold2
	await process_frame

	# 11. Mid-load set_char_color + set_armor + set_night on async CharacterGltf, and _own_copy resource isolation/leak check
	ModelPacks.configure("", [], [], fixture_dir, true)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	var tint_av := Avatar.new()
	tint_av.async_load = true
	root.add_child(tint_av)
	var want_col := Color(0.15, 0.85, 0.35, 1.0)
	tint_av.set_char_color(want_col)
	tint_av.set_armor("heavy-armor")
	tint_av.set_night(0.8)
	var wait_tint := func() -> bool:
		tint_av._process(1.0 / 60.0)
		return not tint_av.has_pending_model()
	var tint_done := await _pump_until(wait_tint, 10000)
	var tint_applied := tint_done and tint_av._gltf != null and tint_av.look == "character-armor-2" \
		and tint_av._gltf._armor_on and is_equal_approx(tint_av._gltf._night, 0.8) \
		and not tint_av._gltf._masked_mats.is_empty()
	if tint_applied:
		for sm: ShaderMaterial in tint_av._gltf._masked_mats:
			var mc3: Variant = sm.get_shader_parameter("char_color")
			if not (mc3 is Color and (mc3 as Color).is_equal_approx(want_col)):
				tint_applied = false
				break
	check(tint_applied, "mid-load set_char_color, set_armor and set_night survive async CharacterGltf install")
	tint_av.queue_free()
	await process_frame

	# _own_copy material/mesh isolation and zero Mesh/Material resource leaks across repeated swaps
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], "", false, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	var leak_av := Avatar.new()
	leak_av.async_load = true
	root.add_child(leak_av)
	var wait_leak := func() -> bool:
		leak_av._process(1.0 / 60.0)
		return not leak_av.has_pending_model()
	await _pump_until(wait_leak, 10000)
	var lib_mesh := ModelLibrary.mesh_for("character") as ArrayMesh
	var own_mesh := leak_av._rig.multimesh.mesh as ArrayMesh
	var mats_isolated := lib_mesh != null and own_mesh != null and own_mesh != lib_mesh and not leak_av._materials.is_empty()
	if mats_isolated:
		for si in lib_mesh.get_surface_count():
			var lm := lib_mesh.surface_get_material(si) as ShaderMaterial
			var om := own_mesh.surface_get_material(si) as ShaderMaterial
			if lm != null and (om == null or om == lm or om.get_shader_parameter("ground_rigid") != true or lm.get_shader_parameter("ground_rigid") == true):
				mats_isolated = false
				break
	check(mats_isolated, "_own_copy clones materials independently with ground_rigid=true without mutating ModelLibrary cache")
	# Warm all 4 looks in ModelLibrary first so resource count tracks only Avatar swap lifecycle
	for arm: String in ["heavy-armor", "power-armor", "mech-armor", ""]:
		leak_av.set_armor(arm)
		await _pump_until(wait_leak, 10000)
	for _i in 3:
		await process_frame
	var res_before_swaps := int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))
	for _c in 10:
		for arm: String in ["heavy-armor", "power-armor", "mech-armor", ""]:
			leak_av.set_armor(arm)
			await _pump_until(wait_leak, 10000)
	for _i in 4:
		await process_frame
	var res_after_swaps := int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))
	check(res_after_swaps <= res_before_swaps,
		"40 repeated async rig swaps via _own_copy leak zero Mesh/Material resources (%d -> %d)" % [res_before_swaps, res_after_swaps])
	leak_av.queue_free()
	await process_frame

	# 12. JobPool --job-pool=off (WorkerThreadPool fallback) for CharacterGltf async load & mid-load cancel
	JobPool.set_mode("off")
	var wtp_gltf := CharacterGltf.new()
	root.add_child(wtp_gltf)
	check(wtp_gltf.start_async_load(gltf_path, "", ""), "CharacterGltf async load starts under --job-pool=off")
	var wtp_done := await _pump_until(func() -> bool: return wtp_gltf.poll_async_load() != CharacterGltf.LOAD_PENDING, 10000)
	check(wtp_done and wtp_gltf.poll_async_load() == CharacterGltf.LOAD_READY and wtp_gltf.finish_async_load(),
		"CharacterGltf async load completes cleanly on WorkerThreadPool fallback (--job-pool=off)")
	wtp_gltf.queue_free()
	var wtp_cancel := CharacterGltf.new()
	root.add_child(wtp_cancel)
	wtp_cancel.start_async_load(gltf_path, "", "")
	wtp_cancel.cancel_async_load()
	check(not wtp_cancel.is_async_loading(), "CharacterGltf mid-load cancel clears state under --job-pool=off")
	wtp_cancel.queue_free()
	await process_frame
	JobPool.set_mode("on")

	# 13. --char-model-async=off legacy sync parity with glTF pack and WorldMirror._prequeue_character_models()
	ModelPacks.configure("", [], [], fixture_dir, true)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	Avatar.char_model_async = false
	var w_sync: Node3D = make_drawn_world.call()
	w_sync.call("_prequeue_character_models")
	check((w_sync.get("_char_warm_models") as Array).is_empty(),
		"--char-model-async=off leaves WorldMirror._char_warm_models empty")
	var sync_gltf_av := Avatar.new()
	sync_gltf_av.world = w_sync
	root.add_child(sync_gltf_av)
	check(sync_gltf_av._gltf != null and sync_gltf_av._rig == null and not sync_gltf_av.has_pending_model(),
		"--char-model-async=off builds CharacterGltf synchronously in _ready()")
	sync_gltf_av.set_armor("mech-armor")
	check(sync_gltf_av._gltf == null and sync_gltf_av._rig != null and sync_gltf_av.is_mech() and not sync_gltf_av.has_pending_model(),
		"--char-model-async=off swaps CharacterGltf -> mech-armor synchronously")
	sync_gltf_av.set_armor("")
	check(sync_gltf_av._gltf != null and sync_gltf_av._rig == null and not sync_gltf_av.is_mech(),
		"--char-model-async=off swaps mech-armor -> CharacterGltf synchronously")
	sync_gltf_av.queue_free()
	w_sync.queue_free()
	Avatar.char_model_async = true
	await process_frame

	# 14. Review-prep edge regressions: ModelPacks busy deferral, PipelineWarm disabled preload, out-of-tree free()
	# 14a. ModelPacks.is_ready() == false: preload_model_names, _rebuild_body and set_armor never call ModelPacks.wait()
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], "", false, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(char_models)
	ModelLibrary._sources.clear()
	var mp_busy_was := ModelPacks._busy
	var mp_fin_was := ModelPacks._finished
	var mp_task_was := ModelPacks._task
	ModelPacks._busy = true
	ModelPacks._finished = false
	ModelPacks._task = -1
	var gltf_en_was := Avatar.gltf_rig_enabled
	Avatar.gltf_rig_enabled = false
	var busy_preloads := Avatar.preload_model_names()
	Avatar.gltf_rig_enabled = gltf_en_was
	check(ModelPacks._busy and busy_preloads.has(Avatar.BODY_MODEL + "@" + ModelPacks.WUBE3DP_ID),
		"preload_model_names under --character-rig=old does not block on ModelPacks.wait() while packs unpack")
	var pav := Avatar.new()
	pav.async_load = true
	root.add_child(pav)
	check(ModelPacks._busy and not pav._body.is_empty() and pav.has_pending_model()
		and pav._pending_kind == "packs" and pav._packs_version == -1,
		"_rebuild_body defers cleanly without calling ModelPacks.wait() when not ModelPacks.is_ready()")
	pav.set_armor("mech-armor")
	pav._process(1.0 / 60.0)
	check(ModelPacks._busy and not pav._body.is_empty() and pav.has_pending_model()
		and pav._pending_kind == "packs",
		"set_armor + _process stay non-blocking and keep placeholder while ModelPacks is still unpacking")
	ModelPacks._busy = mp_busy_was
	ModelPacks._finished = mp_fin_was
	ModelPacks._task = mp_task_was
	var wait_pav := func() -> bool:
		pav._process(1.0 / 60.0)
		return not pav.has_pending_model()
	var pav_done := await _pump_until(wait_pav, 10000)
	check(pav_done and pav.is_mech() and pav._rig != null and pav.look == "character-mech-armor",
		"deferred avatar automatically builds requested mech-armor once ModelPacks.is_ready() becomes true")
	pav.queue_free()
	await process_frame

	# 14b. PipelineWarm.enabled == false: preload_models early-returns and leaves has_preloads() false
	var pw_en3 := PipelineWarm.enabled
	var pw_pre3 := PipelineWarm._preload.duplicate()
	var pw_warm3 := PipelineWarm._preload_warm.duplicate()
	var pw_blk3 := PipelineWarm._preload_blocking.duplicate()
	PipelineWarm._preload.clear()
	PipelineWarm._preload_warm.clear()
	PipelineWarm._preload_blocking.clear()
	PipelineWarm.enabled = false
	PipelineWarm.preload_models(["character", "character-mech-armor"], true)
	check(not PipelineWarm.has_preloads() and PipelineWarm._preload_warm.is_empty() and PipelineWarm._preload_blocking.is_empty(),
		"PipelineWarm.preload_models is a clean no-op when PipelineWarm.enabled == false")
	PipelineWarm._preload = pw_pre3
	PipelineWarm._preload_warm = pw_warm3
	PipelineWarm._preload_blocking = pw_blk3
	PipelineWarm.enabled = pw_en3

	# 14c. Out-of-tree CharacterGltf.free() cancels its JobPool slot via NOTIFICATION_PREDELETE
	var oot_gltf := CharacterGltf.new()
	check(oot_gltf.start_async_load(gltf_path, "", "") and oot_gltf.is_async_loading(),
		"out-of-tree CharacterGltf starts async JobPool task")
	var oot_job_id: int = oot_gltf._async_job_id
	oot_gltf.free()
	check(not JobPool._pooled.has(oot_job_id),
		"out-of-tree CharacterGltf.free() cancels/releases its JobPool slot via NOTIFICATION_PREDELETE")
	var oot_drained := await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	check(oot_drained, "JobPool drains cleanly after out-of-tree CharacterGltf.free()")

	# 14d. Rigged glTF pack active (ready): WorldMirror._prequeue_character_models() never enqueues bare "character"
	ModelPacks.configure("", [], [], fixture_dir, true)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	_clear_model_cache(["character", "character-armor-2", "character-armor-3", "character-mech-armor",
		"character@" + ModelPacks.WUBE3DP_ID])
	var gltf_preloads := Avatar.preload_model_names()
	check(gltf_preloads.has(Avatar.MECH_MODEL) and not gltf_preloads.has(Avatar.BODY_MODEL),
		"Avatar.preload_model_names skips bare 'character' when rigged glTF pack is active (%s)" % [gltf_preloads])
	var w_gltf_pre: Node3D = make_drawn_world.call()
	w_gltf_pre.call("_prequeue_character_models")
	check(not ModelLibrary._jobs.has("character") and not ModelLibrary._cache.has("character")
		and (w_gltf_pre.get("_char_warm_models") as Array).has("character-mech-armor")
		and not (w_gltf_pre.get("_char_warm_models") as Array).has("character"),
		"WorldMirror._prequeue_character_models does not enqueue bare 'character' into ModelLibrary with glTF pack")
	var wait_w_gltf_pre := func() -> bool:
		return int(w_gltf_pre.call("join_left")) == 0
	var w_gltf_pre_ok := await _pump_until(wait_w_gltf_pre, 10000)
	check(w_gltf_pre_ok and ModelLibrary.ready("character-mech-armor")
		and not ModelLibrary._jobs.has("character") and not ModelLibrary._cache.has("character"),
		"glTF pack prequeue finishes join_left() == 0 with character-mech-armor ready and bare 'character' untouched")
	w_gltf_pre.queue_free()
	await process_frame

	# 14e. Rigged glTF pack active while ModelPacks._busy == true: defers cleanly without bare 'character' enqueue
	_clear_model_cache(["character", "character-armor-2", "character-armor-3", "character-mech-armor",
		"character@" + ModelPacks.WUBE3DP_ID])
	ModelLibrary._sources.clear()
	var mp_busy2 := ModelPacks._busy
	var mp_fin2 := ModelPacks._finished
	var mp_task2 := ModelPacks._task
	ModelPacks._busy = true
	ModelPacks._finished = false
	ModelPacks._task = -1
	var w_def: Node3D = make_drawn_world.call()
	w_def.call("_prequeue_character_models")
	check(ModelPacks._busy and bool(w_def.get("_char_warm_deferred"))
		and (w_def.get("_char_warm_models") as Array).is_empty()
		and int(w_def.call("join_left")) > 0 and not ModelLibrary._jobs.has("character"),
		"WorldMirror._prequeue_character_models defers while ModelPacks unpacks without blocking or queuing 'character'")
	ModelPacks._busy = mp_busy2
	ModelPacks._finished = mp_fin2
	ModelPacks._task = mp_task2
	var wait_w_def := func() -> bool:
		return int(w_def.call("join_left")) == 0
	var w_def_ok := await _pump_until(wait_w_def, 10000)
	check(w_def_ok and not bool(w_def.get("_char_warm_deferred")) and ModelLibrary.ready("character-mech-armor")
		and not ModelLibrary._jobs.has("character") and not ModelLibrary._cache.has("character"),
		"deferred WorldMirror prequeue resolves once ModelPacks is ready, warms mech-armor, and leaves bare 'character' unqueued")
	w_def.queue_free()
	await process_frame

	# 14f. Out-of-tree Avatar.free() cancels pending CharacterGltf JobPool slot via NOTIFICATION_PREDELETE
	var oot_av := Avatar.new()
	oot_av.async_load = true
	oot_av._rebuild_body()
	check(oot_av.has_pending_model() and oot_av._pending_gltf != null and oot_av._pending_gltf.is_async_loading(),
		"out-of-tree Avatar starts pending async CharacterGltf load")
	var oot_av_job: int = oot_av._pending_gltf._async_job_id
	oot_av._lantern.free()
	oot_av._flashlight.free()
	oot_av.free()
	check(not JobPool._pooled.has(oot_av_job),
		"out-of-tree Avatar.free() cancels its pending CharacterGltf JobPool slot via NOTIFICATION_PREDELETE")
	var oot_av_drained := await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	check(oot_av_drained, "JobPool drains cleanly after out-of-tree Avatar.free()")

	# 15. Stale glTF pack completion (A visible -> request B -> restore A before B completes)
	var pack_a_dir := ProjectSettings.globalize_path("user://char-stale-pack-a")
	var pack_b_dir := ProjectSettings.globalize_path("user://char-stale-pack-b")
	var path_a := _make_gltf_fixture(pack_a_dir)
	var path_b := _make_gltf_fixture(pack_b_dir)
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_a_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	var stale_av := Avatar.new()
	stale_av.async_load = true
	root.add_child(stale_av)
	var wait_stale_av := func() -> bool:
		stale_av._process(1.0 / 60.0)
		return not stale_av.has_pending_model()
	var stale_a_ok := await _pump_until(wait_stale_av, 10000)
	var node_a: CharacterGltf = stale_av._gltf
	check(stale_a_ok and node_a != null and stale_av._body_source == path_a,
		"stale-completion setup: pack A glTF installed")
	# Switch to pack B, start async load, equip heavy-armor while B is pending, then restore pack A before B finishes.
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_b_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._process(1.0 / 60.0)
	var started_b := stale_av._pending_kind == "gltf" and stale_av._pending_gltf != null and stale_av._pending_gltf_src == path_b
	check(started_b, "stale-completion: switching to pack B started pending glTF load")
	stale_av.set_armor("heavy-armor")
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_a_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._process(1.0 / 60.0)
	await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	stale_av._process(1.0 / 60.0)
	check(stale_av._gltf == node_a and stale_av._body_source == path_a and not stale_av.has_pending_model()
		and stale_av.armor == "heavy-armor" and stale_av.look == Avatar.look_for("heavy-armor") and node_a._armor_on,
		"stale-completion (via _process, equip during B): restoring A cancels pending B, keeps A installed, and shows heavy-armor (armor=%s look=%s on=%s)"
		% [stale_av.armor, stale_av.look, node_a._armor_on])
	# Unequip during pending B, then restore A -> armour must hide cleanly.
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_b_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._process(1.0 / 60.0)
	check(stale_av._pending_kind == "gltf" and stale_av._pending_gltf_src == path_b,
		"stale-completion (unequip): switching to pack B started pending glTF load")
	stale_av.set_armor("")
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_a_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._process(1.0 / 60.0)
	await _pump_until(func() -> bool: return JobPool.pending() == 0, 5000)
	stale_av._process(1.0 / 60.0)
	check(stale_av._gltf == node_a and stale_av._body_source == path_a and not stale_av.has_pending_model()
		and stale_av.armor == "" and stale_av.look == Avatar.look_for("") and not node_a._armor_on,
		"stale-completion (via _process, unequip during B): restoring A cancels pending B and hides armour (armor=%s look=%s on=%s)"
		% [stale_av.armor, stale_av.look, node_a._armor_on])
	# Direct _poll_pending_body() guard: even if B finishes after pack restored to A with new armour before _process checks _packs_version.
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_b_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._process(1.0 / 60.0)
	var b_pend: CharacterGltf = stale_av._pending_gltf
	stale_av.set_armor("heavy-armor")
	await _pump_until(func() -> bool: return b_pend != null and is_instance_valid(b_pend) and b_pend.poll_async_load() != CharacterGltf.LOAD_PENDING, 10000)
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], pack_a_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	stale_av._poll_pending_body()
	check(stale_av._gltf == node_a and stale_av._body_source == path_a and not stale_av.has_pending_model()
		and stale_av.armor == "heavy-armor" and stale_av.look == Avatar.look_for("heavy-armor") and node_a._armor_on,
		"stale-completion (via direct _poll_pending_body, equip during B): rejects ready stale B, keeps A installed, and shows heavy-armor (look=%s on=%s)"
		% [stale_av.look, node_a._armor_on])
	# Same-source pack refresh keeps A, preserves armour visibility, and skips unnecessary rebuild/JSON parses.
	stale_av._process(1.0 / 60.0)
	ModelPacks.version += 1
	stale_av._process(1.0 / 60.0)
	check(stale_av._gltf == node_a and stale_av._body_source == path_a and not stale_av.has_pending_model()
		and stale_av.look == Avatar.look_for("heavy-armor") and node_a._armor_on,
		"same-source pack refresh: keeps A installed with heavy-armor visible and no rebuild")
	var parses_same_inv := CharacterGltf._gltf_char_parses
	stale_av.set_armor("heavy-armor")
	check(CharacterGltf._gltf_char_parses == parses_same_inv and stale_av._gltf == node_a and node_a._armor_on,
		"same-source unchanged-inventory optimization: repeated set_armor does zero extra JSON parses")
	stale_av.queue_free()
	await process_frame

	# 16. is_gltf_character caching by source path and ModelPacks.version (no repeated sync JSON parses)
	var cache_dir := ProjectSettings.globalize_path("user://char-json-cache-fixture")
	var cache_path := _make_gltf_fixture(cache_dir)
	var saved_mp_ver := ModelPacks.version
	CharacterGltf.invalidate_gltf_character_cache(cache_path)
	ModelPacks.version = saved_mp_ver + 1
	var parses_0 := CharacterGltf._gltf_char_parses
	check(CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 1,
		"json-cache: initial valid glTF parses once and returns true")
	# Repeated calls (e.g. from inventory_changed -> set_armor) hit cache with ZERO JSON parses.
	for _i in 5:
		CharacterGltf.is_gltf_character(cache_path)
	check(CharacterGltf._gltf_char_parses == parses_0 + 1,
		"json-cache: repeated calls cause zero additional JSON parses (%d -> %d)" % [parses_0 + 1, CharacterGltf._gltf_char_parses])
	# Overwrite file in place with invalid JSON WITHOUT bumping ModelPacks.version: cached decision stays true.
	var cf_bad := FileAccess.open(cache_path, FileAccess.WRITE)
	cf_bad.store_string("{not-valid-json")
	cf_bad.close()
	check(CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 1,
		"json-cache: repeated call at same (path, ModelPacks.version) hits cache without re-reading JSON")
	# Bump ModelPacks.version -> cache invalidates and re-reads the now-invalid file (cached as false).
	ModelPacks.version = saved_mp_ver + 2
	check(not CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 2,
		"json-cache: ModelPacks.version bump invalidates cache and detects invalid file")
	# Overwrite back to valid WITHOUT bumping ModelPacks.version -> failed decision stays cached (avoids repeated failed loads).
	_make_gltf_fixture(cache_dir)
	for _i in 3:
		if CharacterGltf.is_gltf_character(cache_path):
			check(false, "json-cache: failed decision must stay cached at same version")
	check(not CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 2,
		"json-cache: failed decision stays cached at same (path, ModelPacks.version) with zero retries")
	# Bump ModelPacks.version again -> re-reads valid file -> returns true.
	ModelPacks.version = saved_mp_ver + 3
	check(CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 3,
		"json-cache: ModelPacks.version bump after failure re-reads and succeeds")
	# Explicit invalidate_gltf_character_cache(path) also forces re-read at same version.
	CharacterGltf.invalidate_gltf_character_cache(cache_path)
	check(CharacterGltf.is_gltf_character(cache_path) and CharacterGltf._gltf_char_parses == parses_0 + 4,
		"json-cache: explicit invalidation forces re-read at same version")
	# Avatar-level repeated set_armor with non-mech and mech armor causes zero extra JSON parses on same pack version.
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], cache_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	var cav := Avatar.new()
	cav.async_load = true
	root.add_child(cav)
	var parses_av := CharacterGltf._gltf_char_parses
	cav.set_armor("light-armor")
	cav.set_armor("heavy-armor")
	cav.set_armor("light-armor")
	check(CharacterGltf._gltf_char_parses == parses_av,
		"json-cache: repeated non-mech Avatar armor swaps trigger zero extra JSON parses")
	cav.set_armor("mech-armor")
	cav.set_armor("")
	var parses_after_first_mech := CharacterGltf._gltf_char_parses
	cav.set_armor("mech-armor")
	cav.set_armor("")
	cav.set_armor("mech-armor")
	cav.set_armor("power-armor")
	check(CharacterGltf._gltf_char_parses == parses_after_first_mech,
		"json-cache: repeated mech/non-mech Avatar armor swaps trigger zero extra JSON parses (%d -> %d)"
		% [parses_after_first_mech, CharacterGltf._gltf_char_parses])
	cav.queue_free()
	await process_frame
	# Failed async glTF load is remembered for (src, ModelPacks.version) so repeated set_armor doesn't respawn doomed workers.
	var bad_gltf_dir := ProjectSettings.globalize_path("user://char-corrupt-gltf-noretry")
	DirAccess.make_dir_recursive_absolute(bad_gltf_dir)
	var bgt := FileAccess.open(bad_gltf_dir.path_join("character.gltf"), FileAccess.WRITE)
	bgt.store_string(JSON.stringify({
		"asset": {"version": "2.0"},
		"buffers": [{"uri": "missing_nonexistent.bin", "byteLength": 64}],
		"skins": [{"joints": [0]}],
		"animations": [{"name": "Idle1", "channels": [], "samplers": []}],
		"nodes": [{"name": "Root"}],
		"scenes": [{"nodes": [0]}],
		"scene": 0,
	}))
	bgt.close()
	var bgtp := FileAccess.open(bad_gltf_dir.path_join("pack.json"), FileAccess.WRITE)
	bgtp.store_string(JSON.stringify({"name": "BadGltfNoRetry"}))
	bgtp.close()
	ModelPacks.configure(OS.get_user_data_dir().path_join("no-packs"), [], [], bad_gltf_dir, true, false)
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	var fav := Avatar.new()
	fav.async_load = true
	root.add_child(fav)
	var wait_fav := func() -> bool:
		fav._process(1.0 / 60.0)
		return not fav.has_pending_model()
	var fav_done := await _pump_until(wait_fav, 10000)
	check(fav_done and fav._gltf == null and fav._failed_gltf_src == bad_gltf_dir.path_join("character.gltf"),
		"failed async glTF records failed source and falls back cleanly")
	fav.set_armor("heavy-armor")
	check(fav._pending_kind != "gltf",
		"failed async glTF does not respawn doomed worker on repeated set_armor at same pack version")
	fav.queue_free()
	await process_frame
	ModelPacks.version = saved_mp_ver

	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	ModelLibrary.choices_changed([])
	Avatar.char_model_async = orig_async
	TestEnv.clean()
	print("CHAR_MODEL_ASYNC PASS: %d  FAILS: %d" % [passes, fails])
	quit(1 if fails > 0 else 0)
