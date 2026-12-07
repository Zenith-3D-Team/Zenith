extends SceneTree
## Chunks streaming OUT: a row of chunks let go in one frame (walking over a chunk's edge), measured
## as the frame sees it. Prints the synchronous cost of the `_unload` calls, then plays the frames
## that take the chunks apart (`_free_unloaded` + `FreeLater.step`) and prints their count, the
## longest one and the longest single step, for the switch on and off, interleaved (A/B/A/B).
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/unload_burst_perf_test.gd
##   -- --rows=29 --ents=400 --rounds=3

const TestEnv := preload("res://tests/test_env.gd")
const Switches := preload("res://scripts/switches.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const ChunkView := preload("res://scripts/world/chunk_view.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const CHUNK := 32
const LISTENERS := 19
const PARTS: Array[String] = ["unload_hide", "unload_records", "unload_emit", "unload_nodes", "unload_free"]

var WorldMirror: Script
var passes := 0
var fails := 0


func check(ok: bool, what: String) -> void:
	if ok:
		passes += 1
	else:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("unload-burst-perf-test")
	_run.call_deferred()


func _arg(name: String, fallback: int) -> int:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(name + "="):
			return int(a.substr(name.length() + 1))
	return fallback


func _make_world() -> Node3D:
	var holder := Node3D.new()
	root.add_child(holder)
	var w: Node3D = WorldMirror.new()
	holder.add_child(w)
	w.set_process(false)
	w.surface_index = 1
	w.protos.add_tiles([[0, "grass-1", 80, 120, 60]])
	w.protos.add_entities([
		[1, "wooden-chest", "container", -0.5, -0.5, 0.5, 0.5, 120, 90, 50, 1, 1],
		[2, "stone-furnace", "furnace", -1.0, -1.0, 1.0, 1.0, 110, 110, 110, 2, 2],
		[3, "assembling-machine-1", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 90, 120, 160, 3, 3],
		[4, "small-electric-pole", "electric-pole", -0.5, -0.5, 0.5, 0.5, 100, 70, 40, 1, 1],
		[5, "inserter", "inserter", -0.5, -0.5, 0.5, 0.5, 200, 180, 40, 1, 1],
		[6, "pipe", "pipe", -0.5, -0.5, 0.5, 0.5, 120, 120, 140, 1, 1],
	])
	return w


## Builds `rows` chunks along y = 0 with `ents` records each; returns the chunk coordinates.
func _fill(w: Node3D, rows: int, ents: int, mmis: int) -> Array:
	var coords: Array = []
	var id := 1000
	for x in rows:
		var c := Vector2i(x, 0)
		var cv = ChunkView.new()
		cv.coord = c
		w.chunks[c] = cv
		w.add_child(cv)
		w.handle({"t": "chunk", "cx": x, "cy": 0, "rs": 1, "rv": 1, "n": 1, "parts": 1, "tiles": [0, CHUNK * CHUNK]})
		var e: Array = []
		for i in ents:
			var tx := i % CHUNK
			var ty := (i / CHUNK) % CHUNK
			e.append([id, 1 + (i % 6), (x * CHUNK + tx) * 256 + 128, ty * 256 + 128, (i % 4) * 4])
			id += 1
		w.handle({"t": "ents", "cx": x, "cy": 0, "part": 1, "parts": 1, "e": e})
		w._dirty.erase(c)
		# The chunk's nodes as a build makes them (one MultiMesh per model, a ground mesh), without the
		# worker-thread build: `mmis` MultiMeshInstance3Ds sharing `ents` instances, and the ground.
		var ground := MeshInstance3D.new()
		var pm := PlaneMesh.new()
		pm.subdivide_depth = 31
		pm.subdivide_width = 31
		ground.mesh = pm
		cv.add_child(ground)
		for m in mmis:
			var mmi: MultiMeshInstance3D = cv._new_mmi(null)
			var mm := mmi.multimesh
			mm.mesh = BoxMesh.new()
			mm.instance_count = maxi(1, ents / mmis)
			for k in mm.instance_count:
				mm.set_instance_transform(k, Transform3D(Basis.IDENTITY, Vector3(k % CHUNK, 0.0, k / CHUNK)))
		coords.append(c)
	return coords


## One round: unload the row in one go, then play frames until everything is gone. Returns
## [sync_usec, frames, worst_frame_usec, worst_step_usec, total_usec, records, children].
func _round(rows: int, ents: int, mmis: int) -> Array:
	var w := _make_world()
	var coords := _fill(w, rows, ents, mmis)
	var children := 0
	var records := 0
	for c in coords:
		var cv = w.chunks[c]
		children += cv.get_child_count()
		records += cv.entities.size()
	# entities_changed's listeners (19 in the client: wires, lamps, signals, the alt overlay, ...): each takes
	# the cheap path for an unloaded chunk (`world.chunks.get(c)` is null), so stand-ins that do that lookup.
	for _k in LISTENERS:
		var on_changed := func(c: Vector2i) -> void:
			var _cv = w.chunks.get(c)
		w.entities_changed.connect(on_changed)
	FreeLater.freed = 0
	var probing_was: bool = Probing.on
	Probing.on = true
	var t0 := Time.get_ticks_usec()
	for c in coords:
		w._unload(c)
	var sync := Time.get_ticks_usec() - t0
	var frames := 0
	var worst := 0
	var total := 0
	var worst_fl := 0
	var worst_parts := ""
	var sum_parts := {}
	while frames < 20000:
		FrameBudget.test_next_frame()
		var before := {}
		for k in PARTS:
			before[k] = int(w.prof.get(k, 0))
		var tf := Time.get_ticks_usec()
		w._free_unloaded()
		var tl := Time.get_ticks_usec()
		FreeLater.step()
		var dl := Time.get_ticks_usec() - tl
		var d := Time.get_ticks_usec() - tf
		total += d
		if d > worst:
			worst = d
			var parts: Array = []
			for k in PARTS:
				parts.append("%s %d" % [k, int(w.prof.get(k, 0)) - int(before[k])])
			parts.append("free_later %d" % dl)
			worst_parts = ", ".join(parts)
		for k in PARTS:
			sum_parts[k] = int(sum_parts.get(k, 0)) + int(w.prof.get(k, 0)) - int(before[k])
		worst_fl = maxi(worst_fl, dl)
		frames += 1
		if w._unloaded.is_empty() and FreeLater.waiting() == 0 and w._hide_queue.is_empty():
			break
	Probing.on = probing_was
	var worst_step := int(w.unload_worst_step_usec)
	var what := str(w.unload_worst_step_what)
	var holder := w.get_parent()
	holder.free()
	return [sync, frames, worst, worst_step, total, records, children, worst_fl, what, worst_parts, str(sum_parts)]


## Level-of-detail cross-fades ending together (a band crossed by a zoom: every chunk's fades start in
## one frame and end FADE_SECONDS later, in one frame): `n` fade copies of `inst` instances ended by
## one _advance_fades, then the frames free_later.gd takes. Returns [end_usec, frames, worst_fl_usec].
func _lod_fade_round(n: int, inst: int) -> Array:
	var holder := Node3D.new()
	root.add_child(holder)
	var cv = ChunkView.new()
	holder.add_child(cv)
	for i in n:
		var mmi: MultiMeshInstance3D = cv._new_mmi(null)
		mmi.multimesh.mesh = BoxMesh.new()
		mmi.multimesh.instance_count = 1
		var st = ChunkView.LodState.new()
		st.model = mmi.multimesh.mesh
		var copy := MultiMeshInstance3D.new()
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = st.model
		mm.instance_count = inst
		copy.multimesh = mm
		cv.add_child(copy)
		st.fade = copy
		st.fade_left = 0.001
		cv._lods[mmi] = st
		cv._lod_fading += 1
	var t0 := Time.get_ticks_usec()
	cv._advance_fades(1.0)
	var end_usec := Time.get_ticks_usec() - t0
	var frames := 0
	var worst_fl := 0
	while FreeLater.waiting() > 0 and frames < 10000:
		var tf := Time.get_ticks_usec()
		FreeLater.step()
		worst_fl = maxi(worst_fl, Time.get_ticks_usec() - tf)
		frames += 1
	check(cv._lod_fading == 0, "every fade ended")
	holder.free()
	return [end_usec, frames, worst_fl]


func _run() -> void:
	WorldMirror = load("res://scripts/world/world.gd")
	var fades := _arg("--fades", 200)
	var fade_inst := _arg("--fade-inst", 400)
	var fade_was: bool = ChunkView.lod_fade_free_later
	var fade_res := {true: [], false: []}
	for r in _arg("--rounds", 3):
		for on in [false, true]:
			ChunkView.lod_fade_free_later = on
			var fr := _lod_fade_round(fades, fade_inst)
			fade_res[on].append(fr)
			print("lod_fade_end: free_later=%s round %d: the ending frame %d us, then %d free_later frames, worst %d us" % [on, r, fr[0], fr[1], fr[2]])
	ChunkView.lod_fade_free_later = fade_was
	var fmed := func(arr: Array, i: int) -> int:
		var v: Array = []
		for a in arr:
			v.append(int(a[i]))
		v.sort()
		return int(v[v.size() / 2])
	print("lod_fade_end: medians off: ending frame %d us | on: ending frame %d us, worst free_later frame %d us" % [
		fmed.call(fade_res[false], 0), fmed.call(fade_res[true], 0), fmed.call(fade_res[true], 2)])
	check(int(fmed.call(fade_res[true], 0)) < int(fmed.call(fade_res[false], 0)),
		"lod-fade-free-later: the frame the fades end in is shorter (on %d us, off %d us)" % [fmed.call(fade_res[true], 0), fmed.call(fade_res[false], 0)])
	# Busy chunks (2,000 records each): the step saved is about 0.9 ms per 400 records, and the machine
	# running the suite is loaded, so a small row of busy chunks keeps the A/B margin above the noise.
	var rows := _arg("--rows", 8)
	var ents := _arg("--ents", 2000)
	var rounds := _arg("--rounds", 3)
	var mmis := _arg("--mmis", 8)
	var shared_was: bool = FrameBudget.shared
	var nodl_was: bool = FrameBudget.test_no_deadline
	var other_was: int = FrameBudget.test_other_usec
	FrameBudget.shared = true
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 6000
	var leaves_was: bool = FreeLater.leaves
	var shed_was: bool = WorldMirror.unload_shed
	var results := {true: [], false: []}
	for r in rounds:
		for on in [false, true]:
			WorldMirror.unload_shed = on
			FrameBudget.reset()
			var res := _round(rows, ents, mmis)
			results[on].append(res)
			print("unload_burst: shed=%s round %d: sync %d us, %d frames, worst frame %d us, worst step %d us (%s), worst free_later step %d us, total %d us (%d records, %d children)" % [
				on, r, res[0], res[1], res[2], res[3], res[8], res[7], res[4], res[5], res[6]])
			print("unload_burst:   worst frame's parts: %s; all frames: %s" % [res[9], res[10]])
	WorldMirror.unload_shed = shed_was
	FreeLater.leaves = leaves_was
	FrameBudget.shared = shared_was
	FrameBudget.test_no_deadline = nodl_was
	FrameBudget.test_other_usec = other_was
	var med := func(arr: Array, i: int) -> int:
		var v: Array = []
		for a in arr:
			v.append(int(a[i]))
		v.sort()
		return int(v[v.size() / 2])
	var off: Array = results[false]
	var on: Array = results[true]
	print("unload_burst: medians off: worst frame %d us, worst step %d us, frames %d | on: worst frame %d us, worst step %d us, frames %d" % [
		med.call(off, 2), med.call(off, 3), med.call(off, 1), med.call(on, 2), med.call(on, 3), med.call(on, 1)])
	check(int(off[0][6]) > 0, "chunks had children to free")
	check(int(on[0][5]) > 0, "chunks had records")
	# Off, the slice's longest step is the ChunkView's own free() dropping every record at once (about
	# 0.9 ms per 400 records); on, the records go within the slice and no step holds the frame.
	check(int(med.call(on, 3)) * 2 < int(med.call(off, 3)),
		"unload-shed: the longest single step of the unload slice is under half (on %d us, off %d us)" % [med.call(on, 3), med.call(off, 3)])
	await process_frame
	print("unload_burst_perf_test: %d passed, %d failed (%s)" % [passes, fails, "PASS" if fails == 0 else "FAIL"])
	TestEnv.clean()
	quit(1 if fails > 0 else 0)
