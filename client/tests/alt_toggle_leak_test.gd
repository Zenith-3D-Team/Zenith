extends Node3D
## Headless stress test for Alt-mode toggle leak & stutter fixes:
## 1. Toggling Alt-mode (and UI-only [interface] keys) 60 times does NOT invoke
##    Main._apply_game_settings(), does NOT reallocate shadow atlas or SSAO/SSIL,
##    and debounces disk Settings.save().
## 2. UiModel.set_alt_mode() debounces turning Bridge altc off so rapid Alt toggles
##    preserve Bridge.alt_contents without bumping _alt_turns.
## 3. AltOverlay GPU mode preserves _gpu_chunks & AltIconsNative across 60 toggles,
##    keeps dirty tracking intact while off, and grows _gpu_mm / _gpu_dyn_mm by
##    power-of-2 capacity + multimesh_set_visible_instances (O(1) allocations).
## 4. --alt-toggle-fast=off restores the old immediate behavior.

const MainScript := preload("res://scripts/main.gd")
const Settings := preload("res://scripts/menu/settings.gd")
const Switches := preload("res://scripts/switches.gd")
const SunShadows := preload("res://scripts/world/sun_shadows.gd")
const AltOverlay := preload("res://scripts/ui/factorio/alt_overlay.gd")
const UiModel := preload("res://scripts/ui/factorio/ui_model.gd")
const WorldMirror := preload("res://scripts/world/world.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const MoverLayer := preload("res://scripts/world/movers.gd")
const FluidsPower := preload("res://scripts/world/fluids_power.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	TestEnv.isolate("alt_toggle_leak")
	Switches.reset_cache()
	_test_settings_and_render_idempotency()
	_test_bridge_altc_debounce()
	await _test_alt_overlay_gpu_toggles()
	_test_legacy_switch_off()
	Settings.flush_save()
	Switches.reset_cache()
	TestEnv.clean()
	await get_tree().process_frame
	await get_tree().process_frame
	print("alt_toggle_leak_test: %d passed, %d failed" % [passes, fails])
	print("FAILS: %d" % fails)
	get_tree().quit(1 if fails > 0 else 0)


func _test_settings_and_render_idempotency() -> void:
	Settings.load_settings()
	var env := Environment.new()
	var sun := DirectionalLight3D.new()
	add_child(sun)
	var ss := SunShadows.new()
	ss.sun = sun
	add_child(ss)
	ss.apply_quality("high")
	Settings.apply_ssao(env, true)

	var atlas_before := SunShadows.atlas_calls
	var ssao_before := Settings.ssao_quality_calls
	for _i in 60:
		ss.apply_atlas(true)
		Settings.apply_ssao(env, true)
	check(SunShadows.atlas_calls == atlas_before,
		"SunShadows.apply_atlas(true) is idempotent across 60 calls (%d == %d)" % [SunShadows.atlas_calls, atlas_before])
	check(Settings.ssao_quality_calls == ssao_before,
		"Settings.apply_ssao() is idempotent across 60 calls (%d == %d)" % [Settings.ssao_quality_calls, ssao_before])

	var main: Node = MainScript.new()
	var game_stub := Node3D.new()
	main.set("_game", game_stub)
	var heard := Callable(main, "_on_setting_changed")
	Settings.listen(heard)
	Settings.flush_save()
	var saves_before := Settings.disk_saves

	for i in 60:
		Settings.set_value("interface", "alt_mode", i % 2 == 0)
	check(int(main.get("_apply_game_settings_calls")) == 0,
		"60 Alt toggles do not call Main._apply_game_settings() (calls=%d)" % int(main.get("_apply_game_settings_calls")))
	check(Settings.disk_saves == saves_before and Settings._save_pending,
		"60 hot Alt toggles debounce disk Settings.save() (saves=%d vs %d, pending=%s)" % [Settings.disk_saves, saves_before, Settings._save_pending])

	for ui_key in ["entity_info", "alerts", "shortcut_bar", "auto_sort_inventory", "auto_sort_containers"]:
		Settings.set_value("interface", ui_key, false)
		Settings.set_value("interface", ui_key, true)
	check(int(main.get("_apply_game_settings_calls")) == 0,
		"UI-only [interface] keys do not call Main._apply_game_settings() (calls=%d)" % int(main.get("_apply_game_settings_calls")))
	check(SunShadows.atlas_calls == atlas_before and Settings.ssao_quality_calls == ssao_before,
		"shadow atlas & SSAO calls unchanged during 60+ interface toggles")

	Settings.flush_save()
	check(Settings.disk_saves == saves_before + 1 and not Settings._save_pending,
		"flush_save() commits debounced hot toggles once (%d == %d)" % [Settings.disk_saves, saves_before + 1])

	Settings.unlisten(heard)
	main.free()
	game_stub.free()
	ss.queue_free()
	sun.queue_free()


func _test_bridge_altc_debounce() -> void:
	var prev_alt := Bridge.alt_contents
	Bridge.set_alt_contents(false)
	var model := UiModel.new()
	model.set_alt_mode(true)
	var turn_id := Bridge.alt_contents
	check(turn_id > 0, "UiModel.set_alt_mode(true) activates Bridge.alt_contents (%d)" % turn_id)

	for i in 60:
		model.set_alt_mode(i % 2 == 1)
	check(Bridge.alt_contents == turn_id,
		"60 rapid UiModel Alt toggles preserve Bridge.alt_contents (%d == %d)" % [Bridge.alt_contents, turn_id])

	model.set_alt_mode(false)
	Bridge._process(1.0)
	check(Bridge.alt_contents == turn_id,
		"Bridge.alt_contents stays active before debounce expires (%d)" % Bridge.alt_contents)
	Bridge._process(Bridge.ALTC_OFF_DEBOUNCE_SEC)
	check(Bridge.alt_contents == 0,
		"Bridge.alt_contents turns off after debounce elapses (%d)" % Bridge.alt_contents)

	model.set_alt_mode(true)
	check(Bridge.alt_contents > turn_id,
		"turning Alt back on after debounce bumps _alt_turns (%d > %d)" % [Bridge.alt_contents, turn_id])
	Bridge.set_alt_contents(false)
	if prev_alt > 0:
		Bridge.set_alt_contents(true)


func _test_alt_overlay_gpu_toggles() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"AltIconsNative"):
		print("alt_toggle_leak_test: AltIconsNative not loaded, GPU toggle check skipped")
		return
	var prev_mode := AltOverlay.icons_mode
	var prev_later := AltOverlay.icons_later
	var prev_alt := Bridge.alt_contents
	AltOverlay.icons_mode = "gpu"
	AltOverlay.icons_later = false

	var holder := Node3D.new()
	add_child(holder)
	var w := WorldMirror.new()
	holder.add_child(w)
	w.protos.add_entities([
		[1, "assembling-machine-2", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 150, 150, 150, 3, 3],
		[2, "wooden-chest", "container", -0.35, -0.35, 0.35, 0.35, 100, 100, 100, 1, 1],
		[3, "cargo-wagon", "cargo-wagon", -1.0, -3.0, 1.0, 3.0, 150, 150, 150, 2, 6],
	])
	w.chunks[Vector2i(0, 0)] = ChunkView.new()
	w.chunks[Vector2i(1, 0)] = ChunkView.new()
	for i in 12:
		w._add([100 + i, 1, (2 + i * 2) * 256 + 128, 5 * 256 + 128, 0, {"ai": ["recipe", "iron-gear-wheel"]}])
	w._add([200, 2, 6 * 256 + 128, 10 * 256 + 128, 0])
	w._add([201, 1, 36 * 256 + 128, 5 * 256 + 128, 0, {"ai": ["recipe", "electronic-circuit"]}])

	var fp := FluidsPower.new()
	fp.name = "FluidsPower"
	fp.world = w
	holder.add_child(fp)

	var movers := MoverLayer.new()
	movers.protos = w.protos
	holder.add_child(movers)
	movers.handle({"t": "mv", "k": 1, "l": [[301, 3, 14 * 256, 12 * 256, 0]]})
	movers._process(1.0 / 60.0)

	var stub_gs := GDScript.new()
	stub_gs.source_code = "extends Node3D\nvar world\nvar rig\nvar camera: Camera3D\nvar first_person := false\nvar hovered\nvar movers\nvar remote_fog\nvar eprops := {}\n"
	stub_gs.reload()
	var rig: Node3D = stub_gs.new()
	rig.camera = Camera3D.new()
	rig.add_child(rig.camera)
	holder.add_child(rig)
	rig.camera.position = Vector3(14, 24, 28)
	rig.camera.look_at(Vector3(14, 0, 8))

	var fake_player: Node3D = stub_gs.new()
	fake_player.world = w
	fake_player.rig = rig
	fake_player.movers = movers
	holder.add_child(fake_player)

	var fake_model: Node3D = stub_gs.new()
	fake_model.eprops = {
		1: {"x": {"ids": [0, -0.2, 1.0], "isq": [["m", 0, 0.7, 0.5, 4, 2, 1.1, -0.1]]}},
		3: {"x": {"isq": [["c", 0, 0, 0.5, 4, 1, 1.1, -0.1]]}},
	}
	holder.add_child(fake_model)

	var overlay := AltOverlay.new()
	overlay.model = fake_model
	overlay.player = fake_player
	overlay.on = true
	holder.add_child(overlay)

	Bridge.set_alt_contents(true)
	w.handle({"t": "ac", "g": Bridge.alt_contents, "l": [[200, "coal", ["stone"]]]})
	w.handle({"t": "am", "g": Bridge.alt_contents, "l": [[301, 0, ["iron-plate", "copper-plate"]]]})

	for _step in 10:
		overlay._process(1.0 / 60.0)
		await get_tree().process_frame
		if overlay._gpu_check.is_empty():
			break

	var init_uploads := overlay.gpu_uploads
	var init_allocs := overlay.gpu_allocs
	var init_dyn_allocs := overlay.gpu_dyn_allocs
	var init_chunks := overlay._gpu_chunks.size()
	var init_nat_chunks := int(overlay._gpu_nat.call("chunk_count"))
	var init_instances := overlay.gpu_instances
	check(init_uploads >= 1 and init_allocs == 1 and init_dyn_allocs == 1 and init_instances > 0 and overlay._gpu_check.is_empty(),
		"GPU AltOverlay initialized (uploads=%d allocs=%d dyn_allocs=%d instances=%d chunks=%d)" % [init_uploads, init_allocs, init_dyn_allocs, init_instances, init_chunks])
	var headless := DisplayServer.get_name() == "headless"
	var rs_ok := true if headless else (RenderingServer.multimesh_get_visible_instances(overlay._gpu_mm) == init_instances
		and RenderingServer.multimesh_get_instance_count(overlay._gpu_mm) >= 64)
	check(overlay._gpu_alloc >= 64 and rs_ok,
		"GPU MultiMesh uses power-of-2 capacity (%d) and visible instances (%d)" % [overlay._gpu_alloc, init_instances])

	for i in 60:
		overlay.on = (i % 2 == 0)
		overlay._process(1.0 / 60.0)
	await get_tree().process_frame

	check(overlay._gpu_chunks.size() == init_chunks and int(overlay._gpu_nat.call("chunk_count")) == init_nat_chunks,
		"60 Alt toggles preserve _gpu_chunks (%d == %d) and AltIconsNative (%d == %d)" % [overlay._gpu_chunks.size(), init_chunks, int(overlay._gpu_nat.call("chunk_count")), init_nat_chunks])
	check(overlay.gpu_allocs == init_allocs and overlay.gpu_dyn_allocs == init_dyn_allocs,
		"60 Alt toggles perform 0 extra MultiMesh reallocations (allocs=%d dyn_allocs=%d)" % [overlay.gpu_allocs, overlay.gpu_dyn_allocs])
	check(overlay.gpu_uploads == init_uploads,
		"60 Alt toggles perform 0 redundant buffer uploads when unchanged (uploads=%d == %d)" % [overlay.gpu_uploads, init_uploads])

	# Dirty tracking while Alt is off updates only the dirty chunk and grows within capacity.
	overlay.on = false
	overlay._process(1.0 / 60.0)
	w._add([400, 1, 8 * 256 + 128, 14 * 256 + 128, 0, {"ai": ["recipe", "copper-cable"]}])
	w._add([401, 1, 12 * 256 + 128, 14 * 256 + 128, 0, {"ai": ["recipe", "iron-plate"]}])
	w.entities_changed.emit(Vector2i(0, 0))
	check(overlay._gpu_check.has(Vector2i(0, 0)) and not overlay._gpu_check.has(Vector2i(1, 0)),
		"dirty tracking while Alt is off marks only the changed chunk")
	overlay.on = true
	overlay._process(1.0 / 60.0)
	await get_tree().process_frame
	check(overlay.gpu_instances == init_instances + 2 and overlay.gpu_allocs == init_allocs
		and (headless or RenderingServer.multimesh_get_visible_instances(overlay._gpu_mm) == overlay.gpu_instances),
		"dirty chunk updates on Alt re-enable without reallocating within capacity (instances=%d allocs=%d)" % [overlay.gpu_instances, overlay.gpu_allocs])

	# Exceeding 64 instances doubles capacity once (128), then shrinking does not reallocate.
	for j in 60:
		w._add([500 + j, 1, (j % 16) * 256 + 128, (16 + j / 16) * 256 + 128, 0, {"ai": ["recipe", "steel-plate"]}])
	w.entities_changed.emit(Vector2i(0, 0))
	overlay._process(1.0 / 60.0)
	await get_tree().process_frame
	var grown_cap := overlay._gpu_alloc
	var grown_allocs := overlay.gpu_allocs
	check(grown_cap == 128 and grown_allocs == init_allocs + 1
		and (headless or RenderingServer.multimesh_get_visible_instances(overlay._gpu_mm) == overlay.gpu_instances),
		"growing past 64 doubles capacity to 128 in 1 alloc (cap=%d allocs=%d vis=%d)" % [grown_cap, grown_allocs, overlay.gpu_instances])

	# Remove those 60 entities -> visible instances shrink, allocation count stays O(1).
	for j in 60:
		w._remove(500 + j)
	w.entities_changed.emit(Vector2i(0, 0))
	overlay._process(1.0 / 60.0)
	await get_tree().process_frame
	check(overlay.gpu_allocs == grown_allocs and overlay.gpu_instances == init_instances + 2
		and (headless or RenderingServer.multimesh_get_visible_instances(overlay._gpu_mm) == overlay.gpu_instances),
		"shrinking instances keeps capacity (allocs=%d) and updates visible instances (%d)" % [overlay.gpu_allocs, overlay.gpu_instances])

	Bridge.set_alt_contents(false)
	if prev_alt > 0:
		Bridge.set_alt_contents(true)
	AltOverlay.icons_mode = prev_mode
	AltOverlay.icons_later = prev_later
	overlay.queue_free()
	holder.queue_free()


func _test_legacy_switch_off() -> void:
	check(Switches.is_known("--alt-toggle-fast=off"), "--alt-toggle-fast is registered in Switches.REGISTRY")
	Switches.set_test_args(PackedStringArray(["--alt-toggle-fast=off"]))
	check(not Settings.alt_toggle_fast(), "--alt-toggle-fast=off disables fast toggle mode")

	Settings.flush_save()
	var saves_before := Settings.disk_saves
	Settings.set_value("interface", "alt_mode", true)
	check(Settings.disk_saves == saves_before + 1 and not Settings._save_pending,
		"--alt-toggle-fast=off writes hot toggle to disk immediately (%d == %d)" % [Settings.disk_saves, saves_before + 1])

	var prev_alt := Bridge.alt_contents
	var model := UiModel.new()
	model.set_alt_mode(true)
	model.set_alt_mode(false)
	check(Bridge.alt_contents == 0,
		"--alt-toggle-fast=off clears Bridge.alt_contents immediately on off")
	if prev_alt > 0:
		Bridge.set_alt_contents(true)
	Settings.set_value("interface", "alt_mode", false)
	Switches.reset_cache()
