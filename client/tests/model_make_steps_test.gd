extends SceneTree
## (--job-pool, --model-make, walk-t4) Models loaded the new way (their .glb read on Zenith's job pool, their make
## on the main thread spread over frames in steps: poll() within the `models` share) against the old way
## (--job-pool=off: WorkerThreadPool, --model-make=whole: made in one go), frame by frame as a world polls:
## every model the same both ways (surfaces, arrays, materials and their parameters or rows, metas, bounds,
## moving parts with their materials, tops, rigs). Then the gain: the worst poll() frame and the frames over
## 3 ms while the models load, each way: a cold first load made as the switches say, then both ways warm.
## Default: a sample of every built-in pack plus the models with special makes (tiers, belts, rigs, creatures,
## silo, trees); `-- all`: every built-in pack model.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/model_make_steps_test.gd
## Prints "MODEL MAKE STEPS FAILS: 0" when all match.

const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")
const TestEnv := preload("res://tests/test_env.gd")

## Models whose make does more than commit a Load: tiers made from a base, belts, rigs, creatures, the silo,
## trees, splitters, moving parts, an exported scene's fallback names.
const SPECIAL := ["assembling-machine-1", "assembling-machine-2", "assembling-machine-3", "transport-belt",
	"fast-transport-belt", "express-transport-belt", "underground-belt-output", "splitter", "fast-splitter",
	"inserter", "fast-inserter", "long-handed-inserter", "burner-inserter", "rocket-silo", "small-biter",
	"medium-spitter", "big-worm-turret", "biter-spawner", "tree-01", "tree-05", "pumpjack", "steam-engine",
	"electric-mining-drill", "lab", "radar", "oil-refinery", "pipe", "stone-wall", "gun-turret", "locomotive",
	"cargo-wagon", "car", "tank", "spidertron", "roboport", "accumulator", "storage-tank", "foundry"]
## Every this-many'th model of each pack (sorted) joins the sample.
const SAMPLE_EVERY := 12
const OVER_USEC := 3000

static var fails := 0


static func fail(what: String) -> void:
	fails += 1
	if fails <= 40:
		print("FAIL ", what)


func _initialize() -> void:
	TestEnv.isolate("model-make-steps-test")
	_run.call_deferred()


func _names() -> Array:
	var names: Array = SPECIAL.duplicate()
	var all := OS.get_cmdline_user_args().has("all")
	for pack: String in ModelLibrary.ModelPacks.BUILTIN:
		if not DirAccess.dir_exists_absolute(ModelLibrary.ModelPacks.BUILTIN_DIR + pack):
			continue  # (the Factorio pack draws pictures: no folder of models)
		var files: Array = []
		for f in DirAccess.get_files_at(ModelLibrary.ModelPacks.BUILTIN_DIR + pack):
			if f.ends_with(".glb"):
				files.append(f.get_basename())
		files.sort()
		for i in files.size():
			if all or i % SAMPLE_EVERY == 0:
				names.append("%s@%s" % [files[i], pack])
	return names


func _run() -> void:
	var names := _names()
	print("MODEL MAKE STEPS: %d models" % names.size())
	# The first load is cold (shaders, materials, the disk caches of a fresh user://): made the way the switches
	# say (run once with `-- --job-pool=off --model-make=whole` for the cold numbers before); then both ways warm.
	var cold := await _load_all(names, JobPool.mode, ModelLibrary.make_steps)
	var old := await _load_all(names, "off", false)
	var new := await _load_all(names, "on", true)
	var same := 0
	for name: String in names:
		var why := compare(old["models"][name], new["models"][name])
		if why != "":
			fail("%s: %s" % [name, why])
		else:
			same += 1
	print("MODEL MAKE STEPS: %d of %d the same both ways" % [same, names.size()])
	cold["label"] = "cold, " + str(cold["label"])
	for way in [cold, old, new]:
		print("MODEL MAKE %s: worst poll %.2f ms, frames over 3 ms %d / over 6 ms %d of %d, polls with work %d, load %.0f ms, job threads %d"
			% [way["label"], way["worst"] / 1000.0, way["over"], way["over6"], way["frames"], way["busy"], way["ms"], way["threads"]])
	print("MODEL MAKE steps: %d, slowest step %.2f ms" % [new["steps"], new["step_max"] / 1000.0])
	# The big makes (the silo 18-23 ms, a model's first surfaces) were one poll each; in steps no poll should come
	# near that (headless timings: a loose bound).
	if int(old["worst"]) > 10000 and int(new["worst"]) > maxi(int(old["worst"]) * 3 / 4, 8000):
		fail("in steps the worst poll is %.1f ms (whole: %.1f ms)" % [new["worst"] / 1000.0, old["worst"] / 1000.0])
	await _mid_make_checks(old["models"])
	ModelLibrary.make_steps = true
	JobPool.set_mode("on")
	print("MODEL MAKE STEPS FAILS: %d" % fails)
	JobPool.quit()
	TestEnv.clean()
	quit(1 if fails > 0 else 0)


## Every model of `names` asked for (ready()) and polled a frame at a time until all are made, `pool` and
## `steps` as the switches say. {"models": name -> snapshot, timings}.
func _load_all(names: Array, pool: String, steps: bool) -> Dictionary:
	ModelLibrary.choices_changed([])  # nothing made or read yet
	JobPool.set_mode(pool)
	ModelLibrary.make_steps = steps
	ModelLibrary.make_step_count = 0
	ModelLibrary.make_step_max_usec = 0
	ModelLibrary.slowest.clear()
	await process_frame
	var t0 := Time.get_ticks_usec()
	var worst := 0
	var over := 0
	var over6 := 0
	var frames := 0
	var busy := 0
	var left := names.duplicate()
	while not left.is_empty() and frames < 20000:
		var still: Array = []
		for name: String in left:
			if not ModelLibrary.ready(name):
				still.append(name)
		left = still
		var p0 := Time.get_ticks_usec()
		ModelLibrary.poll()
		var spent := Time.get_ticks_usec() - p0
		frames += 1
		if spent > 200:
			busy += 1
		worst = maxi(worst, spent)
		if spent > 2 * OVER_USEC:
			over6 += 1
		if spent > OVER_USEC:
			over += 1
			if OS.get_cmdline_user_args().has("verbose"):
				print("  slow poll %.2f ms (slowest step so far %.2f ms, steps %d): %s" % [spent / 1000.0, ModelLibrary.make_step_max_usec / 1000.0, ModelLibrary.make_step_count, ModelLibrary.slowest.slice(-2).map(func(e: Array) -> String: return "%s %.1f ms (%s)" % [e[1], e[0], e[4]])])
		await process_frame
	if not left.is_empty():
		fail("%s: %d models never ready (%s)" % [pool, left.size(), left.slice(0, 5)])
	var out := {"models": {}, "worst": worst, "over": over, "over6": over6, "frames": frames, "busy": busy,
		"ms": (Time.get_ticks_usec() - t0) / 1000.0, "steps": ModelLibrary.make_step_count,
		"step_max": ModelLibrary.make_step_max_usec, "threads": JobPool.threads(),
		"label": "%s, %s" % ["job pool" if pool != "off" else "WorkerThreadPool", "steps" if steps else "whole"]}
	for name: String in names:
		out["models"][name] = snapshot(name)
	return out


## What a model is, as values: its mesh, parts, top and rig.
static func snapshot(name: String) -> Dictionary:
	var mesh := ModelLibrary.mesh_for(name)
	var parts: Array = []
	for part in ModelLibrary.parts_for(name):
		parts.append({"kind": part.kind, "roller": part.roller, "model": part.model, "source": part.source,
			"pivot": part.pivot, "axis": part.axis, "upright": part.upright, "slide": part.slide, "lit": part.lit,
			"top": part.top, "bake": part.bake.size(), "mesh": mesh_values(part.mesh)})
	var rig: Dictionary = ModelLibrary._rigs.get(name, {})
	return {"mesh": mesh_values(mesh), "parts": parts, "top": ModelLibrary._tops.get(name, -1.0),
		"rig": rig.keys().size(), "glows": ModelLibrary.glows(mesh) if mesh != null else false}


static func mesh_values(mesh: Mesh) -> Variant:
	if mesh == null:
		return null
	var out := {"aabb": mesh.get_aabb(), "surfaces": []}
	if mesh is ArrayMesh:
		out["custom_aabb"] = (mesh as ArrayMesh).custom_aabb
	var metas: Array = []
	for m in mesh.get_meta_list():
		metas.append(str(m))
	metas.sort()
	out["metas"] = metas
	for i in mesh.get_surface_count():
		var arrays := ModelLods.arrays_of(mesh as ArrayMesh, i) if mesh is ArrayMesh else mesh.surface_get_arrays(i)
		var sizes: Array = []
		for a in arrays:
			sizes.append(a.size() if a != null and (a is Array or typeof(a) >= TYPE_PACKED_BYTE_ARRAY) else -1)
		var verts: Variant = arrays[Mesh.ARRAY_VERTEX] if arrays.size() > Mesh.ARRAY_VERTEX else null
		out["surfaces"].append({"sizes": sizes, "hash": hash(verts), "index": hash(arrays[Mesh.ARRAY_INDEX]) if arrays.size() > Mesh.ARRAY_INDEX else 0,
			"format": mesh.surface_get_format(i), "material": material_values(mesh.surface_get_material(i))})
	return out


static func material_values(material: Material) -> Variant:
	if material == null:
		return null
	var out := {"class": material.get_class(), "name": material.resource_name, "priority": material.render_priority}
	if material is ShaderMaterial:
		var sm := material as ShaderMaterial
		out["shader"] = sm.shader.resource_path if sm.shader != null else ""
		var params := {}
		if sm.shader != null:
			for u: Dictionary in sm.shader.get_shader_uniform_list():
				params[str(u["name"])] = value_of(sm.get_shader_parameter(str(u["name"])))
		out["params"] = params
		if sm.has_meta(ModelLods.ROWS_META):
			var rows: Array = []
			for row in sm.get_meta(ModelLods.ROWS_META):
				rows.append(material_values(row))
			out["rows"] = rows
		out["next"] = material_values(sm.next_pass)
	return out


## A parameter's value; a texture by its size and format (each load makes its own texture objects).
static func value_of(v: Variant) -> Variant:
	if v is Texture2D:
		var t := v as Texture2D
		return ["texture", t.get_width(), t.get_height(), t.resource_path]
	if v is Object:
		return ["object", (v as Object).get_class()]
	return v


static func compare(a: Variant, b: Variant, at := "") -> String:
	if typeof(a) != typeof(b):
		return "%s: %s vs %s" % [at, type_string(typeof(a)), type_string(typeof(b))]
	if a is Dictionary:
		var ka: Array = (a as Dictionary).keys()
		var kb: Array = (b as Dictionary).keys()
		ka.sort()
		kb.sort()
		if ka != kb:
			return "%s: keys %s vs %s" % [at, ka, kb]
		for k in ka:
			var why := compare(a[k], b[k], "%s.%s" % [at, k])
			if why != "":
				return why
		return ""
	if a is Array:
		if (a as Array).size() != (b as Array).size():
			return "%s: %d vs %d entries" % [at, (a as Array).size(), (b as Array).size()]
		for i in (a as Array).size():
			var why := compare(a[i], b[i], "%s[%d]" % [at, i])
			if why != "":
				return why
		return ""
	if a is float and is_nan(a) and is_nan(b):
		return ""
	return "" if a == b else "%s: %s vs %s" % [at, str(a).left(80), str(b).left(80)]


## A model's job submitted and waited for as poll() would, its make not begun: its Load.
func _read(name: String) -> Variant:
	ModelLibrary.ready(name)
	var entry: Array = ModelLibrary._jobs.get(name, [])
	if entry.is_empty():
		return null
	var load: ModelLibrary.Load = entry[1]
	entry[0] = JobPool.submit(load.run, JobPool.NEAR, "test " + name, load)
	JobPool.wait(entry[0])
	return load


## The make interrupted: mesh_for() with only some parts committed, and at TAIL_FEET with the silo's mask job
## not done (both give the model made whole); choices_changed() part-way through steps and with that job (no
## job left anywhere, nothing half-made kept).
func _mid_make_checks(whole: Dictionary) -> void:
	JobPool.set_mode("on")
	ModelLibrary.make_steps = true
	ModelLibrary.choices_changed([])
	var parted := ""
	for name in ["pumpjack", "steam-engine", "assembling-machine-2", "spidertron", "radar", "lab"]:
		var load = _read(name)
		if load != null and load.ok and load.parts.size() >= 2:
			while load.staged_groups < load.groups.size():
				ModelLibrary._stage(load, 1, true, true)
			ModelLibrary._stage(load, 1, true, true)  # one part
			if load.staged_parts >= 1 and load.staged_parts < load.parts.size():
				parted = name
				ModelLibrary.mesh_for(name)
				var why := compare(whole[name], snapshot(name))
				if why != "":
					fail("%s made by mesh_for() with %d of %d parts staged differs: %s" % [name, load.staged_parts, load.parts.size(), why])
				break
		ModelLibrary.mesh_for(name)
	if parted == "":
		fail("no model with 2+ moving parts to stop part-way")
	# The silo at TAIL_FEET, its mask job not done.
	var silo = _read("rocket-silo")
	var silo_at := _silo_to_feet(silo)
	if silo_at != "":
		fail(silo_at)
	else:
		ModelLibrary.mesh_for("rocket-silo")
		var why := compare(whole["rocket-silo"], snapshot("rocket-silo"))
		if why != "":
			fail("rocket-silo made by mesh_for() at TAIL_FEET differs: %s" % why)
	# choices_changed part-way: models polled a few frames, the silo at TAIL_FEET.
	ModelLibrary.choices_changed([])
	var some: Array = SPECIAL.filter(func(n: String) -> bool: return n != "rocket-silo")
	for i in 4:
		for n: String in some:
			ModelLibrary.ready(n)
		ModelLibrary.poll()
		await process_frame
	silo = _read("rocket-silo")
	silo_at = _silo_to_feet(silo)
	if silo_at != "":
		fail(silo_at)
	var half := 0
	for n: String in ModelLibrary._jobs:
		var l = ModelLibrary._jobs[n][1]
		if l.staged_groups > 0 or not l.tail.is_empty():
			half += 1
	ModelLibrary.choices_changed([])
	JobPool.pump()
	if JobPool.pending() != 0 or not ModelLibrary._jobs.is_empty() or not ModelLibrary._rigs.is_empty():
		fail("choices_changed part-way left %d jobs in the pool, %d model jobs, %d rigs" % [JobPool.pending(), ModelLibrary._jobs.size(), ModelLibrary._rigs.size()])
	print("MODEL MAKE mid-make: mesh_for() with %s part-staged and the silo at TAIL_FEET, choices_changed with %d half-made" % [parted, half])


## Stages the silo up to TAIL_FEET with its mask job submitted and not done; "" or what went wrong.
func _silo_to_feet(silo) -> String:
	if silo == null or not silo.ok:
		return "rocket-silo didn't read"
	ModelLibrary._stage(silo, 0, true)
	var through := ModelLibrary._tail("rocket-silo", silo, Time.get_ticks_usec() + 5000000)
	if through or int(silo.tail.get("at", -1)) != ModelLibrary.TAIL_FEET or not silo.tail.has("mask_job"):
		return "rocket-silo didn't stop at TAIL_FEET (at %s, through %s)" % [silo.tail.get("at"), through]
	if JobPool.is_done(int(silo.tail["mask_job"])):
		return "the silo's mask job finished before mesh_for() (too fast to test)"
	return ""
