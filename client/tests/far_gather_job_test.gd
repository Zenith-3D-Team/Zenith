extends SceneTree
## Far chunks' gather off the main thread (walk-stutter task 6a, --far-gather): FarGatherNative's groups
## against far_chunks.gd's GDScript (fill_from_lists, then each slow record), byte for byte, on the mock's
## busy base (14 of its densest chunks, `fixtures/far_gather_busy.jsonl`, recorded as
## tools/bench/world_stream.py records the whole base):
##  1. per chunk, the C++ groups put in before the slow records (--far-gather=native) and after them
##     (--far-gather=job): same models in the same order, same transforms (var_to_bytes), same nature set;
##  2. _collect end to end with --far-gather main, native and job: every chunk's groups and tinted equal;
##  3. a lists' job parked until done (_poll_gathers) put in as the GDScript would; a stale one let go;
##  3b. small made-up lists: only slow records, none at all, a slow record on a kept model's shared list, a
##     part model that is also a later kept model (FarGatherNative + _put_lists against the GDScript's order);
##  4. the whole pipeline (gather, bakes, merges, installs) in each mode: every chunk merged, the merged
##     meshes' arrays byte-equal, the main thread's time and the merges a second printed.
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> -s res://tests/far_gather_job_test.gd \
##       [-- --input=<abs .jsonl> --loops=3]
## Skips (exit 0) when FarGatherNative isn't loaded.

const ChunkView := preload("res://scripts/world/chunk_view.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

var _input := "res://tests/fixtures/far_gather_busy.jsonl"
var _loops := 3
var _fails := 0
var _checks := 0


func _initialize() -> void:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--input="):
			_input = a.get_slice("=", 1)
		elif a.begins_with("--loops="):
			_loops = maxi(1, int(a.get_slice("=", 1)))
	call_deferred("_run")


func check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_fails += 1
		print("FAIL: ", what)


func _run() -> void:
	FarChunks.FarMergeCache.mode = "off"  # (every pass merges: the modes compared, not kept meshes)
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"FarGatherNative"):
		print("far_gather_job_test: FarGatherNative not loaded, skipped")
		quit(0)
		return
	var msgs: Array = []
	var f := FileAccess.open(_input, FileAccess.READ)
	if f == null:
		print("FAR_GATHER_JOB_TEST FAIL: no input ", _input)
		quit(1)
		return
	while not f.eof_reached():
		var line := f.get_line()
		if line.is_empty():
			continue
		var m: Variant = JSON.parse_string(line)
		if m is Dictionary:
			msgs.append(m)
	f.close()
	var host := Node3D.new()
	root.add_child(host)
	var w: Node3D = load("res://scripts/world/world.gd").new()
	host.add_child(w)
	w.set_process(false)
	var far: FarChunks = w.far_chunks
	far.set_process(false)
	for m: Dictionary in msgs:
		if str(m.get("t", "")) == "chunk":
			w._spawn_chunk(Vector2i(int(m.get("cx", 0)), int(m.get("cy", 0))), [])
	for m: Dictionary in msgs:
		w.handle(m)
	var cvs: Array = []
	var entities := 0
	for c: Vector2i in w.chunks:
		var cv: ChunkView = w.chunks[c]
		if not cv.entities.is_empty():
			cvs.append(cv)
			entities += cv.entities.size()
	cvs.sort_custom(func(a: ChunkView, b: ChunkView) -> bool: return a.coord.y < b.coord.y or (a.coord.y == b.coord.y and a.coord.x < b.coord.x))
	# Models made: builds and gathers until none waits for one (as world_stream_bench.gd).
	var until := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < until:
		ModelLibrary.poll()
		var waiting := false
		for cv: ChunkView in cvs:
			await cv.collect_entities(w.protos, w.working, 0, false)
			waiting = waiting or cv.waiting_models or cv.belt_waiting
			var ws := FarChunks.State.new()
			for rec in cv.entities.values():
				far._gather(cv, ws, rec)
			if not FarChunks.collect_cache:
				continue
			for rec in cv.entities.values():
				if rec.belt_ends != 0:
					var pr = w.protos.entity(rec.proto_id)
					if pr != null:
						for place: Array in ModelLibrary.belt_end_places(pr.name, pr.type, rec.dir, rec.pos, rec.belt_ends):
							waiting = (not ModelLibrary.ready(place[0])) or waiting
		if not waiting:
			break
		await process_frame
	w._dirty.clear()
	w._dirty_live.clear()
	# A full build each, its lists kept (chunk_view.gd DrawLists).
	for cv: ChunkView in cvs:
		cv.draw_rev += 1
		await cv.collect_entities(w.protos, w.working, 0, false)
		var job: ChunkView.ChunkPrepJob = cv._prep_pending
		cv._prep_pending = null
		job.run()
		await cv.apply_prepared(job, w.working, null, null, 0)
	w._dirty.clear()
	w._dirty_live.clear()
	var with_lists := 0
	for cv: ChunkView in cvs:
		if cv.draw_lists != null:
			with_lists += 1
	print("chunks=%d entities=%d with_lists=%d collect_cache=%s" % [cvs.size(), entities, with_lists, FarChunks.collect_cache])
	check(cvs.size() >= 10 and with_lists == cvs.size(), "every chunk built with kept lists (%d of %d)" % [with_lists, cvs.size()])

	_per_chunk(far, cvs)
	var by_mode := {}
	for mode: String in ["native", "job"]:
		by_mode[mode] = await _collect_all(w, far, cvs, mode)
	check(by_mode["job"] == by_mode["native"], "_collect with --far-gather=job matches --far-gather=native (%d chunks)" % cvs.size())
	_parked(far, cvs)
	_synthetic()
	var meshes := {}
	for mode: String in ["job", "native"]:
		meshes[mode] = await _pipeline(w, far, cvs, mode)
	check(meshes["job"] == meshes["native"], "merged meshes with --far-gather=job byte-equal to native's")
	FarChunks.gather_mode = "job"
	print("far_gather_job_test: %d checks, %d failed" % [_checks, _fails])
	print("FAR_GATHER_JOB_TEST %s" % ("PASS" if _fails == 0 else "FAIL"))
	w.set_process(false)
	host.queue_free()
	await process_frame
	quit(0 if _fails == 0 else 1)


## Groups as bytes: each model's place in the order (by its resource id), its transforms (var_to_bytes).
static func _groups_bytes(groups: Dictionary) -> Array:
	var out: Array = []
	for mesh: Mesh in groups:
		out.append([mesh.get_instance_id(), var_to_bytes(groups[mesh] as Array)])
	return out


static func _state_bytes(s: FarChunks.State) -> Array:
	var tinted: Array = []
	for t: Array in s.tinted:
		tinted.append([(t[0] as Mesh).get_instance_id(), var_to_bytes([t[1], t[2]])])
	var nature: Array = []
	for mesh: Mesh in s.nature:
		nature.append(mesh.get_instance_id())
	nature.sort()
	return [_groups_bytes(s.groups), tinted, nature]


## Reference fill_from_lists spec in GDScript for verifying FarGatherNative on busy chunks.
static func _ref_fill_from_lists(far: FarChunks, cv: ChunkView, s: FarChunks.State) -> bool:
	var lists = cv.get("draw_lists")
	if lists == null or cv.building or far.world == null:
		return false
	var dirty = far.world.get("_dirty")
	if dirty is Dictionary and (dirty as Dictionary).get(cv.coord, false) == true:
		return false
	if not cv.lists_valid(far.world.protos, null):
		return false
	for mesh: Mesh in lists.far_xf:
		var ptype: String = lists.far_type[mesh]
		if FarChunks._kept_type(ptype) or not FarChunks.bakeable(mesh):
			continue
		var xforms: Array = lists.far_xf[mesh]
		if s.groups.has(mesh):
			for x: Transform3D in xforms:
				FarChunks._add(s, mesh, x)
		else:
			s.groups[mesh] = xforms
			s.shared[mesh] = true
		if ptype == "tree" or ptype == "plant":
			s.nature[mesh] = true
		for part: ModelLibrary.AnimPart in lists.far_parts[mesh]:
			if part.lit or part.mesh == null or not FarChunks.bakeable(part.mesh):
				continue
			for x: Transform3D in xforms:
				FarChunks._add(s, part.mesh, Transform3D(Basis.IDENTITY, x.origin) if part.upright else x)
	return true


## 1: per chunk, the GDScript reference against FarGatherNative put in before and after the slow records; times.
func _per_chunk(far: FarChunks, cvs: Array) -> void:
	var t_gd := 0
	var t_job_main := 0
	var t_nat_run := 0
	var t_sync := 0
	var t_snap := 0
	var n_slow := 0
	var parts := 0
	var equal_sync := 0
	var equal_job := 0
	for l in _loops:
		for cv: ChunkView in cvs:
			var ref := FarChunks.State.new()
			var t0 := Time.get_ticks_usec()
			var ok := _ref_fill_from_lists(far, cv, ref)
			for rec in (cv.draw_lists.far_slow if ok else cv.entities.values()):
				far._gather(cv, ref, rec)
			t_gd += Time.get_ticks_usec() - t0
			# --far-gather=native: the C++ groups first, the slow records added to them here.
			var sy := FarChunks.State.new()
			t0 = Time.get_ticks_usec()
			var job: Array = far._lists_job(cv, sy)
			var nat: RefCounted = job[0]
			nat.call("run")
			FarChunks._put_lists(sy, nat, job[1])
			for rec in cv.draw_lists.far_slow:
				far._gather(cv, sy, rec)
			t_sync += Time.get_ticks_usec() - t0
			# --far-gather=job: the slow records into groups of their own (main), the C++ (the job) put in after.
			var jb := FarChunks.State.new()
			t0 = Time.get_ticks_usec()
			job = far._lists_job(cv, jb)
			t_snap += Time.get_ticks_usec() - t0
			for rec in cv.draw_lists.far_slow:
				far._gather(cv, jb, rec)
			var main_part := Time.get_ticks_usec() - t0
			nat = job[0]
			nat.call("run")
			t_nat_run += int(nat.call("usec"))
			if l == 0:
				parts += int(nat.call("added"))
				n_slow += cv.draw_lists.far_slow.size()
			t0 = Time.get_ticks_usec()
			FarChunks._put_lists(jb, nat, job[1])
			t_job_main += main_part + Time.get_ticks_usec() - t0
			if l == 0:
				var rb := _state_bytes(ref)
				if _state_bytes(sy) == rb:
					equal_sync += 1
				if _state_bytes(jb) == rb:
					equal_job += 1
	check(equal_sync == cvs.size(), "native groups put in first equal the GDScript's (%d of %d chunks)" % [equal_sync, cvs.size()])
	check(equal_job == cvs.size(), "native groups put in after the slow records equal the GDScript's (%d of %d chunks)" % [equal_job, cvs.size()])
	check(parts > 1000, "the lists' job expands parts (%d transforms added)" % parts)
	var n := float(_loops)
	print("per pass over %d chunks: GDScript gather %.2f ms; main thread with --far-gather=job %.2f ms (+ %.2f ms in the job; its input %.2f ms, %d slow records); --far-gather=native %.2f ms" % [
		cvs.size(), t_gd / 1000.0 / n, t_job_main / 1000.0 / n, t_nat_run / 1000.0 / n, t_snap / 1000.0 / n, n_slow, t_sync / 1000.0 / n])


## Every chunk asked and gathered through _collect with `mode`: [[coord, State bytes], ...]; prints the main
## thread's time in _collect.
func _collect_all(w, far: FarChunks, cvs: Array, mode: String) -> Array:
	FarChunks.gather_mode = mode
	var spent := 0
	var frames := 0
	for _l in _loops:
		for cv: ChunkView in cvs:
			cv.far.far = true
			cv.far.groups = {}
			cv.far.nature = {}
			FarChunks.ask(cv)
		far._waiting.clear()
		var until := Time.get_ticks_msec() + 20000
		while Time.get_ticks_msec() < until:
			var t0 := Time.get_ticks_usec()
			far._collect()
			spent += Time.get_ticks_usec() - t0
			frames += 1
			JobPool.pump(0)
			if far._collecting.is_empty() and far._gathers.is_empty() and FarChunks._asked.is_empty():
				break
			await process_frame
	var out: Array = []
	var gathered := 0
	for cv: ChunkView in cvs:
		var s: FarChunks.State = cv.far
		if s.phase == FarChunks.WAITING:
			gathered += 1
		out.append([cv.coord, _state_bytes(s)])
		s.phase = FarChunks.IDLE
		s.far = false
	far._waiting.clear()
	check(gathered == cvs.size(), "--far-gather=%s: every chunk gathered (%d of %d)" % [mode, gathered, cvs.size()])
	print("_collect --far-gather=%s: main thread %.2f ms a pass over %d chunks (%d calls)" % [mode, spent / 1000.0 / _loops, cvs.size(), frames])
	return out


## Every chunk merged with `mode` (bakes made again): the merged meshes' arrays; prints the main thread's time
## and the merges a second.
func _pipeline(w, far: FarChunks, cvs: Array, mode: String) -> Array:
	FarChunks.gather_mode = mode
	FarChunks._bakes.clear()
	var keep_cap := FarChunks.installs_per_frame
	FarChunks.installs_per_frame = 0
	for cv: ChunkView in cvs:
		var s: FarChunks.State = cv.far
		s.far = true
		s.covers = false
		s.full = true
		s.groups = {}
		s.nature = {}
		FarChunks.ask(cv)
	var spent := 0
	var started := Time.get_ticks_usec()
	var until := Time.get_ticks_msec() + 60000
	var merged := 0
	while Time.get_ticks_msec() < until:
		var t0 := Time.get_ticks_usec()
		far._collect()
		far._poll_bakes()
		far._start_merges()
		far._install()
		spent += Time.get_ticks_usec() - t0
		JobPool.pump(0)
		merged = 0
		for cv: ChunkView in cvs:
			if cv.far.phase == FarChunks.IDLE and cv.far.covers:
				merged += 1
		if merged == cvs.size():
			break
		await process_frame
	var wall := Time.get_ticks_usec() - started
	w._dirty.clear()
	w._dirty_live.clear()
	FarChunks.installs_per_frame = keep_cap
	check(merged == cvs.size(), "--far-gather=%s: every chunk merged (%d of %d)" % [mode, merged, cvs.size()])
	var out: Array = []
	for cv: ChunkView in cvs:
		var s: FarChunks.State = cv.far
		var mesh: ArrayMesh = s.node.mesh if s.node != null else null
		var surfaces: Array = []
		if mesh != null:
			for i in mesh.get_surface_count():
				surfaces.append(var_to_bytes(mesh.surface_get_arrays(i)))
		out.append([cv.coord, surfaces])
		s.far = false
		s.covers = false
		s.phase = FarChunks.IDLE
	print("pipeline --far-gather=%s: %d merges in %.1f ms (%.0f a second), main thread %.2f ms" % [
		mode, merged, wall / 1000.0, merged / maxf(wall / 1000000.0, 0.000001), spent / 1000.0])
	return out


## 3: a chunk whose lists' job outlived its slow records (in _gathers) is put in once done, as the GDScript
## gathers it; one asked again meanwhile (stale) is let go and never reaches _waiting.
func _parked(far: FarChunks, cvs: Array) -> void:
	FarChunks.gather_mode = "job"
	var cv: ChunkView = cvs[0]
	var ref := FarChunks.State.new()
	var ok := _ref_fill_from_lists(far, cv, ref)
	for rec in (cv.draw_lists.far_slow if ok else cv.entities.values()):
		far._gather(cv, ref, rec)
	var before := JobPool.pending()
	for stale: bool in [false, true]:
		var s: FarChunks.State = cv.far
		s.far = true
		s.groups = {}
		s.shared = {}
		s.tinted = []
		s.nature = {}
		s.serial += 1
		s.phase = FarChunks.GATHERING
		var job: Array = far._lists_job(cv, s)
		var id := JobPool.submit(Callable(job[0], &"run"), JobPool.FAR, "far gather", job[0])
		for rec in cv.draw_lists.far_slow:
			far._gather(cv, s, rec)
		far._gathers.append([cv, s.serial, id, job[0], job[1]])
		if stale:
			s.serial += 1  # asked again meanwhile
		var until := Time.get_ticks_msec() + 5000
		while not far._gathers.is_empty() and Time.get_ticks_msec() < until:
			far._poll_gathers()
			JobPool.pump(0)
		var waiting := far._waiting.size()
		if stale:
			check(waiting == 0 and s.phase == FarChunks.GATHERING, "a stale parked job is let go (%d waiting)" % waiting)
		else:
			check(waiting == 1 and s.phase == FarChunks.WAITING and _state_bytes(s) == _state_bytes(ref),
				"a parked job is put in once done, the GDScript's groups (%d waiting)" % waiting)
		far._waiting.clear()
		s.phase = FarChunks.IDLE
		s.far = false
	JobPool.pump(0)
	check(JobPool.pending() <= before, "parked jobs let go (pending %d, before %d)" % [JobPool.pending(), before])


## 3b: FarGatherNative and _put_lists on made-up lists against fill_from_lists' then _gather's way (FarChunks._add).
## `bases`: [[mesh, transforms, [[part mesh, upright], ...]], ...]; `slow`: [[mesh, transform], ...].
func _synthetic() -> void:
	var a := BoxMesh.new()
	var b := BoxMesh.new()
	var c := BoxMesh.new()
	var x1 := Transform3D(Basis(Vector3.UP, 0.5), Vector3(1, 0, 2))
	var x2 := Transform3D(Basis(), Vector3(3, 0, 4))
	var x3 := Transform3D(Basis(Vector3.UP, 1.0), Vector3(5, 0, 6))
	var cases := {
		"only slow records": [[], [[a, x1], [b, x2], [a, x3]]],
		"nothing": [[], []],
		"a slow record on a kept model's shared list": [[[a, [x1, x2], []]], [[a, x3]]],
		"a part model that is also a later kept model": [[[a, [x1, x2], [[b, false], [c, true]]], [b, [x3], []]], [[c, x2]]],
	}
	for name: String in cases:
		var bases: Array = cases[name][0]
		var slow: Array = cases[name][1]
		var kept_lists: Array = []
		for base: Array in bases:
			kept_lists.append((base[1] as Array).duplicate())
		# The GDScript: the kept lists (shared, copied before an addition), then each slow record.
		var ref := FarChunks.State.new()
		for base: Array in bases:
			var mesh: Mesh = base[0]
			if ref.groups.has(mesh):
				for x: Transform3D in base[1]:
					FarChunks._add(ref, mesh, x)
			else:
				ref.groups[mesh] = base[1]
				ref.shared[mesh] = true
			for part: Array in base[2]:
				for x: Transform3D in base[1]:
					FarChunks._add(ref, part[0], Transform3D(Basis.IDENTITY, x.origin) if part[1] else x)
		for r: Array in slow:
			FarChunks._add(ref, r[0], r[1])
		# --far-gather=job: the slow records first into groups of their own, the C++ groups put in after.
		var jb := FarChunks.State.new()
		for r: Array in slow:
			FarChunks._add(jb, r[0], r[1])
		var ids := {}
		var meshes: Array = []
		var base_ids := PackedInt32Array()
		var base_xf: Array = []
		var part_start := PackedInt32Array()
		var part_ids := PackedInt32Array()
		var part_up := PackedByteArray()
		for base: Array in bases:
			for m: Mesh in [base[0]] + (base[2] as Array).map(func(p: Array) -> Mesh: return p[0]):
				if not ids.has(m):
					ids[m] = meshes.size()
					meshes.append(m)
			part_start.append(part_ids.size())
			base_ids.append(int(ids[base[0]]))
			base_xf.append(base[1])
			for part: Array in base[2]:
				part_ids.append(int(ids[part[0]]))
				part_up.append(1 if part[1] else 0)
		part_start.append(part_ids.size())
		var nat: RefCounted = ClassDB.instantiate("FarGatherNative")
		nat.call("set_input", meshes.size(), base_ids, base_xf, part_start, part_ids, part_up)
		nat.call("run")
		FarChunks._put_lists(jb, nat, meshes)
		var same := _groups_bytes(jb.groups) == _groups_bytes(ref.groups)
		var untouched := true
		for i in bases.size():
			untouched = untouched and var_to_bytes(bases[i][1]) == var_to_bytes(kept_lists[i])
		check(same and untouched, "made-up lists, %s: the GDScript's groups, kept lists untouched (%s, %s)" % [name, same, untouched])
