extends SceneTree
## walk-t9: item models' imported scenes (res://) read off the main thread.
## - _scene_mesh (the scene's own state, no node made) finds the same mesh as _mesh_of (instancing it), every
##   built-in item scene.
## - A plain (non-PBR) built-in item scene read on Zenith's job pool (_read_scene, its own uncached copy) is the
##   same mesh byte for byte as the main thread's (--item-scenes-later=off), both with the pool and on
##   WorkerThreadPool (--job-pool=off).
## - First appearance never blocks the main thread: ready() for a not-yet-read item answers within a timing
##   bound, far under a main-thread read, and the item is drawn without its model till the read is in.
## - --item-scenes-later=old: every res:// item through its scene on the main thread (0.3.1's exported game).
## - The exporter ships the built-in items' .glb files beside their scenes (models_export.gd).
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/item_scene_reads_test.gd
## Prints "ITEM SCENE READS FAILS: 0" when all pass; quits with 1 otherwise.

const ItemModels := preload("res://scripts/world/item_models.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const TestEnv := preload("res://tests/test_env.gd")

const ITEMS_DIR := "res://assets/models/packs/placeholders/items/"
## A first ready() of a not-yet-read item may take this long at most (it only submits a job).
const FIRST_ASK_USEC := 3000

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("PASS: " if cond else "FAIL: ") + what)
	if not cond:
		_fails += 1


func _initialize() -> void:
	TestEnv.isolate("item_scene_reads_test")
	_run.call_deferred()


func _items() -> Array:
	var out: Array = []
	for f in DirAccess.get_files_at(ITEMS_DIR):
		if f.ends_with(".glb"):
			out.append(f.get_basename())
	out.sort()
	return out


func _clear() -> void:
	ItemModels.wait_all()
	ItemModels._cache.clear()
	ItemModels._paths.clear()
	ItemModels._pbrs.clear()
	ItemModels._all_ready.clear()


## A mesh as bytes: surface arrays (the renderer's copy, the dummy renderer keeps them), formats, materials'
## stored settings (textures by size and format), so two reads of one scene compare equal.
func _mesh_bytes(mesh: Mesh) -> PackedByteArray:
	if mesh == null:
		return PackedByteArray()
	var out: Array = [mesh.get_class(), mesh.get_surface_count(), mesh.get_aabb()]
	for i in mesh.get_surface_count():
		out.append(mesh.surface_get_arrays(i))
		out.append((mesh as ArrayMesh).surface_get_format(i) if mesh is ArrayMesh else 0)
		out.append(_material_values(mesh.surface_get_material(i)))
	return var_to_bytes(out)


func _material_values(m: Material) -> Array:
	if m == null:
		return []
	var out: Array = [m.get_class()]
	for p: Dictionary in m.get_property_list():
		if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE) or str(p["name"]) in ["resource_path", "resource_scene_unique_id"]:
			continue
		var v: Variant = m.get(str(p["name"]))
		if v is Texture2D:
			v = [v.get_class(), (v as Texture2D).get_width(), (v as Texture2D).get_height()]
		elif v is Material:
			v = _material_values(v as Material)
		elif v is Object:
			v = (v as Object).get_class()
		out.append([str(p["name"]), v])
	return out


func _run() -> void:
	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	var items := _items()
	_check(items.size() > 100, "the built-in items' scenes are there (%d)" % items.size())

	# Plain (non-PBR) built-in items: Placeholders' PBR off (Settings > Model packs).
	var pbr_was := ModelPacks.placeholder_pbr
	ModelPacks.placeholder_pbr = false
	var probe := ModelPacks.item_model_path("iron-plate")
	_check(probe.begins_with("res://") and not ModelPacks.pbr(probe) and ItemModels._main_only(probe, false),
		"iron plate: a plain imported scene (%s)" % probe)
	var sample: Array = []
	for name: String in items:
		var path := ModelPacks.item_model_path(name)
		if path.begins_with(ITEMS_DIR) and not ModelPacks.pbr(path):
			sample.append(name)
		if sample.size() >= 24:
			break
	_check(sample.size() >= 12, "plain built-in items to read (%d)" % sample.size())

	# 2. Main thread (--item-scenes-later=off): the reference meshes and what each costs there.
	_clear()
	ItemModels.later = true
	ItemModels.scenes_later = false
	var ref := {}
	var main_usec: Array = []
	for name: String in sample:
		var t0 := Time.get_ticks_usec()
		var at_once := ItemModels.ready(name)
		main_usec.append(Time.get_ticks_usec() - t0)
		if not at_once:
			_check(false, "--item-scenes-later=off: %s ready at once (read here)" % name)
		ref[name] = _mesh_bytes(ItemModels.mesh_for(name))
	main_usec.sort()
	print("main-thread scene reads: median %d us, max %d us (%d items)" % [main_usec[main_usec.size() / 2], main_usec[-1], main_usec.size()])

	# 1 (after the main thread's timings, which want uncached loads). The scene's own state finds the instanced scene's mesh.
	var same := 0
	for name: String in items:
		var packed := load(ITEMS_DIR + name + ".glb") as PackedScene
		if packed != null and is_same(ItemModels._scene_mesh(packed), ItemModels._mesh_of(packed)):
			same += 1
	_check(same == items.size(), "_scene_mesh = _mesh_of for every built-in item scene (%d of %d)" % [same, items.size()])

	# 3. On the job pool and on WorkerThreadPool: never blocking, the same meshes.
	ItemModels.scenes_later = true
	JobPool.set_mode("on")
	JobPool.native()  # (the pool's threads started, as in a game long before items appear)
	for way in ["on", "off"]:
		JobPool.set_mode(way)
		JobPool.native()
		_clear()
		var asks: Array = []
		var reads := ItemModels.reads_later
		for name: String in sample:
			var t0 := Time.get_ticks_usec()
			var now := ItemModels.ready(name)
			asks.append(Time.get_ticks_usec() - t0)
			if now:
				_check(false, "%s: %s ready at its first ask (read on the main thread)" % [way, name])
		# The median, not the worst: a busy PC may set one ask aside for milliseconds, a read here costs every one.
		asks.sort()
		var median: int = asks[asks.size() / 2]
		_check(median < FIRST_ASK_USEC, "%s: first ask of %d new items never blocks (median %d us < %d, worst %d)" % [
			way, sample.size(), median, FIRST_ASK_USEC, asks[-1]])
		_check(not ItemModels._jobs.is_empty() or ItemModels.reads_later > reads, "%s: the reads went to threads" % way)
		if way == "on":
			_check(JobPool.native(), "on: Zenith's job pool")
		var left := sample.duplicate()
		for f in 2000:
			left = left.filter(func(n: String) -> bool: return not ItemModels.ready(n))
			if left.is_empty():
				break
			await process_frame
		_check(left.is_empty(), "%s: every read ends and its item is ready (%d left)" % [way, left.size()])
		_check(ItemModels.reads_later == reads + sample.size(), "%s: all %d read on threads (%d)" % [way, sample.size(), ItemModels.reads_later - reads])
		var differ := 0
		for name: String in sample:
			if _mesh_bytes(ItemModels.mesh_for(name)) != ref[name]:
				differ += 1
				print("  differs: ", name)
		_check(differ == 0, "%s: %d meshes the same as the main thread's, %d differ" % [way, sample.size(), differ])
	JobPool.set_mode("on")

	# mesh_for overtaking a scene read (a caller that doesn't ask ready()): answers at once with its own load,
	# never waiting for the job thread's (uncached) load.
	_clear()
	var name0: String = sample[0]
	_check(not ItemModels.ready(name0), "overtaken: its read started")
	var t1 := Time.get_ticks_usec()
	var overtaken := ItemModels.mesh_for(name0)
	print("overtaking mesh_for: %d us" % (Time.get_ticks_usec() - t1))
	_check(overtaken != null and _mesh_bytes(overtaken) == ref[name0] and not ItemModels._jobs.has(name0),
		"overtaken: mesh_for answers with the same mesh, the job let go")
	for f in 600:
		JobPool.pump()
		ItemModels.ready(name0)
		if JobPool.pending() == 0 and ItemModels._orphans.is_empty():
			break
		await process_frame
	_check(JobPool.pending() == 0, "overtaken: the dropped read freed by the pool's drain")
	ModelPacks.placeholder_pbr = pbr_was

	# 4. --item-scenes-later=old: PBR items through their scene on the main thread even with their .glb there.
	_clear()
	ModelPacks.placeholder_pbr = true  # (--placeholder-pbr)
	ModelPacks.set_pbr_overrides({}, {ModelPacks.pbr_model_key(ModelPacks.LAST_ID, "iron-plate", true): true})  # (its PBR on, Model packs)
	var pbr_path := ModelPacks.item_model_path("iron-plate")
	if ModelPacks.pbr(pbr_path):
		_check(not ItemModels._main_only(pbr_path, true), "a PBR item with its .glb: read from the .glb (on a thread)")
		ItemModels.scenes_old = true
		_check(ItemModels._main_only(pbr_path, true) and ItemModels.ready("iron-plate") and ItemModels.mesh_for("iron-plate") != null,
			"--item-scenes-later=old: through its scene on the main thread")
		ItemModels.scenes_old = false
	else:
		_check(false, "Placeholders' items PBR with its pack's PBR on (%s)" % pbr_path)
	ModelPacks.set_pbr_overrides({}, {})
	ModelPacks.placeholder_pbr = pbr_was

	# 5. The exporter: the built-in items' .glb shipped beside their scenes; other models' as before.
	var exporter: Script = load("res://addons/zenith_export/models_export.gd")
	if exporter != null and exporter.can_instantiate():
		_check(bool(exporter.call("ships_item_glb", ITEMS_DIR + "iron-plate.glb")), "export: an item's .glb shipped")
		_check(not bool(exporter.call("ships_raw", ITEMS_DIR + "iron-plate.glb")), "export: its scene kept (not skipped)")
		_check(not bool(exporter.call("ships_item_glb", "res://assets/models/packs/placeholders/wooden-chest.glb")),
			"export: entity models as before")
	else:
		print("SKIP: the exporter script needs the editor build")

	_clear()
	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	print("ITEM SCENE READS FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
