extends SceneTree
## A new chunk's decoratives are made one thing at a time (decoratives.gd _warm_one): a finished job with many new
## kinds and model files, given no time (_finish_jobs(0), the least a frame grants), may read at most one model file or
## make one kind a step, adds nothing to the tree until all are there, and ends with the same node as all at once.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/decor_warm_test.gd

const Decoratives := preload("res://scripts/world/decoratives.gd")

const FLAT := 6
const GRASS := 4
const MODELS := 4  # kinds, two model files each

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("%s %s" % ["PASS" if ok else "FAIL", what])


func _init() -> void:
	_run.call_deferred()


func _models() -> PackedStringArray:
	var dir := "res://assets/models/packs/placeholders/decoratives"
	var out := PackedStringArray()
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".glb"):
			out.append(dir + "/" + f)
	out.sort()
	return out.slice(0, MODELS * 2)


func _job(paths: PackedStringArray) -> Object:
	var job: Object = Decoratives.BuildJob.new()
	job.chunk = Vector2i.ZERO
	job.version = 1
	for i in FLAT + GRASS + MODELS:
		var data: Object = Decoratives.KindData.new()
		data.name = "warm-%02d" % i
		data.uvs.append(Vector4(0, 1, 1, 0))
		var buffer := PackedFloat32Array()
		buffer.resize(2 * Decoratives.STRIDE)
		for j in buffer.size():
			buffer[j] = float((i + j) % 7)
		var group: Array = [data.name, buffer, 2, data, 0]
		if i < FLAT + GRASS:
			var atlas := Image.create(64, 64, false, Image.FORMAT_RGBA8)
			atlas.fill(Color(0.2, 0.5, 0.1, 1.0))
			data.atlas = atlas
			if i >= FLAT:
				data.grass_height = 0.3
				data.grass_cells = 4
				group[4] = 1
		else:
			data.upright = true
			data.has_flat = false
			var k := (i - FLAT - GRASS) * 2
			data.model_paths = PackedStringArray([paths[k], paths[k + 1]])
			group.append([[buffer, 2], [buffer, 2]])
		job.groups.append(group)
	return job


## Kinds made plus model files read so far.
func _done(job: Object) -> int:
	var n := Decoratives._model_mesh_cache.size()
	for g: Array in job.groups:
		if g[3].kind != null:
			n += 1
	return n


func _shot(node: Node) -> Array:
	var out: Array = []
	if node == null:
		return out
	for c in node.get_children():
		var m := c as MultiMeshInstance3D
		var mat := m.material_override as ShaderMaterial
		out.append([m.multimesh.instance_count, m.multimesh.buffer, m.multimesh.mesh.get_class(),
			m.multimesh.mesh.get_surface_count(), mat.shader.resource_path, m.layers, m.cast_shadow])
	return out


func _build(paths: PackedStringArray, usec: int) -> Dictionary:
	Decoratives._model_mesh_cache.clear()
	var d: Node3D = Decoratives.new()
	root.add_child(d)
	d.set_process(false)
	var job: Object = _job(paths)
	d._versions[job.chunk] = job.version
	d._jobs.append([-1, job])
	var steps := 0
	var most := 0
	var longest := 0
	var early := false
	while not d._jobs.is_empty() and steps < 200:
		var before := _done(job)
		var t0 := Time.get_ticks_usec()
		d._finish_jobs(usec)
		longest = maxi(longest, Time.get_ticks_usec() - t0)
		steps += 1
		most = maxi(most, _done(job) - before)
		if not d._jobs.is_empty() and d._chunks.has(job.chunk):
			early = true
	var out := {"steps": steps, "most": most, "longest": longest, "early": early,
		"shot": _shot(d._chunks.get(job.chunk)), "grass": (d._grass_lists.get(job.chunk, []) as Array).size()}
	d.free()
	return out


func _run() -> void:
	var paths := _models()
	check(paths.size() == MODELS * 2, "model files found: %d" % paths.size())
	_build(paths, 1 << 30)  # (first loads of the scripts and shaders are no part of either run)
	var whole := _build(paths, 1 << 30)
	var sliced := _build(paths, 0)
	print("all at once: %d step(s), longest %.1f ms, %d things in one step" % [whole.steps, whole.longest / 1000.0, whole.most])
	print("sliced: %d step(s), longest %.1f ms, %d things in one step" % [sliced.steps, sliced.longest / 1000.0, sliced.most])
	check(whole.steps == 1, "with time to spare the chunk is made in one go")
	check(sliced.most <= 1, "a step without time makes one thing at most (made %d)" % sliced.most)
	check(not sliced.early, "nothing in the tree before all is made")
	check(sliced.shot.size() > 0 and sliced.shot == whole.shot, "the same nodes either way (%d MultiMeshes)" % sliced.shot.size())
	check(sliced.grass == whole.grass and sliced.grass == GRASS, "the same raised plants (%d)" % sliced.grass)
	print("decor_warm_test: %s" % ("OK" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails else 0)
