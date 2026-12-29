extends SceneTree
## Distant Horizon section bookkeeping (perf-w4-dh), each new way against the old one kept behind its switch:
## - --dh-retire-index: a retiring node's indexed lookup (_retiree_ready_indexed, last blocker first) frees it
##   exactly when the old scan of every section would (_retiree_ready_scan), on random layouts and flags;
##   has_mesh_for_chunk finds the same retiring nodes by key as by walking them all.
## - --dh-retire-index + --dh-vis-incremental: two instances (switches on / off) driven through the same moves,
##   chunk loads/unloads/fades, set_chunk, builds and installs hold the same retiring nodes and the same node
##   `visible` after every update step.
## - --dh-sub-scan: the row scan (_collect_want_batch_rows) asks for the same chunks and leaves the same section
##   flags as the old scan once drained, with a fake disk cache and charted runs; with its budget at 0 (one
##   block row a call, resumed from the section's cursor) too.
## - a chunk held but not on the client's copy of the chart, and one in a region without a count yet, are asked for
##   again within the 20 s question once the server's count of the region rises (not only at the next chart).
## Prints the old and new µs of the retire lookup at ~1000 sections / 80 retiring nodes.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/dh_sections_test.gd

const DistantHorizon := preload("res://scripts/world/distant_horizon.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")
const LodData := preload("res://scripts/world/lod_data.gd")
const LodMesher := preload("res://scripts/world/lod_mesher.gd")
const LodCache := preload("res://scripts/world/lod_cache.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const TestEnv := preload("res://tests/test_env.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")


class FakeChunk extends LodData.LodChunk:
	func _init() -> void:
		res = 4


class FakeCache extends RefCounted:
	var loaded := {}  # Vector2i region -> true
	var disk := {}  # Vector2i chunk -> FakeChunk

	func is_region_loaded(rx: int, ry: int) -> bool:
		return loaded.has(Vector2i(rx, ry))

	func request_region(_rx: int, _ry: int) -> void:
		pass

	func get_chunk(cx: int, cy: int) -> Variant:
		return disk.get(Vector2i(cx, cy))


class FakeBridge extends Node:
	var connected := true
	var world_ready := true
	var lod_supported := true
	var sent: Array = []

	func send(cmd: Dictionary) -> void:
		sent.append(cmd)

	## The messages of one kind since the last look, and forgets them all.
	func take(act: String) -> Array:
		var out := sent.filter(func(cmd: Dictionary) -> bool: return cmd["act"] == act)
		sent.clear()
		return out


class BridgedHorizon extends "res://scripts/world/distant_horizon.gd":
	var fake: FakeBridge
	var due: Array = []  # (`noted`: the sections whose mesh would be started, instead of starting it)
	var noted := false

	func _section_has_pending_cache_reads(st: SectionState) -> bool:
		if not noted:
			return super(st)
		due.append(st.key)
		return true

	func _bridge_node() -> Node:
		return fake


var fails := 0
var _free_nodes: Array = []


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _init() -> void:
	TestEnv.isolate("dh-sections-test")
	call_deferred("_run")


func _run() -> void:
	_test_retire_lookup()
	_test_sequence()
	_test_sub_scan()
	_test_dh_cache_slice_invalidation()
	_test_narrow_inval_default()
	_test_spike_slice_and_worker_aabb()
	_test_urgent_handoff_selection()
	_test_clear_sections_free_later_matrix()
	_test_held_off_chart()
	_test_first_region_count()
	_test_off_chart_spread()
	_test_first_counts_far()
	_test_missing_first()
	_test_settle()
	for n: Variant in _free_nodes:
		if is_instance_valid(n):
			(n as Node).free()
	print("dh_sections_test: %s" % ("PASS" if fails == 0 else "FAILS %d" % fails))
	quit(0 if fails == 0 else 1)


## --dh-narrow-inval is on by default from 0.3.3 (the belt v1 launch file turns it off for its run).
func _test_narrow_inval_default() -> void:
	var dh := _new_dh()
	check(bool(dh.get("narrow_inval")), "--dh-narrow-inval on by default")
	var ov_off: Dictionary = DistantHorizon.cli_override(PackedStringArray(["--dh-narrow-inval=off"]))
	check(ov_off.has("narrow_inval") and not bool(ov_off["narrow_inval"]), "--dh-narrow-inval=off turns it off")
	var ov_none: Dictionary = DistantHorizon.cli_override(PackedStringArray())
	check(not ov_none.has("narrow_inval"), "no --dh-narrow-inval flag: no override (the default stands)")


func _node(vis := true) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.visible = vis
	_free_nodes.append(mi)
	return mi


func _new_dh() -> Node3D:
	var dh: Node3D = DistantHorizon.new()
	dh.enabled = true
	_free_nodes.append(dh)
	return dh


## Sections of ring_sections(center, radius) with random build flags.
func _fill_sections(dh: Node3D, rng: RandomNumberGenerator, center: Vector2i, radius: int) -> void:
	for spec: Dictionary in DistantHorizon.ring_sections(center, radius, 0, "medium", "balanced"):
		var st := DistantHorizon.SectionState.new()
		st.key = spec["key"]
		st.level = int(spec["level"])
		st.sx = int(spec["sx"])
		st.sy = int(spec["sy"])
		st.sec_chunks = int(spec["sec_chunks"])
		st.cell_tiles = float(spec["cell_tiles"])
		_rand_flags(st, rng)
		dh._sections[st.key] = st


func _rand_flags(st: Object, rng: RandomNumberGenerator) -> void:
	st.node = _node() if rng.randf() < 0.6 else null
	st.has_data = rng.randf() < 0.7
	st.built_empty = rng.randf() < 0.3
	st.dirty = rng.randf() < 0.4
	st.building = rng.randf() < 0.2


## Retiring nodes from another layout's sections.
func _add_retirees(dh: Node3D, rng: RandomNumberGenerator, center: Vector2i, radius: int, n: int) -> void:
	var specs := DistantHorizon.ring_sections(center, radius, 0, "medium", "balanced")
	for i in n:
		var spec: Dictionary = specs[rng.randi_range(0, specs.size() - 1)]
		var sec := int(spec["sec_chunks"])
		dh._retire_add({
			"node": _node(rng.randf() < 0.85),
			"rect": Rect2i(int(spec["sx"]) * sec, int(spec["sy"]) * sec, sec, sec),
			"level": int(spec["level"]),
			"chunk_mask": rng.randi() & 0xffff,
			"key": spec["key"],
		})


func _test_retire_lookup() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7001
	var cases := 0
	var mesh_cases := 0
	for layout in 12:
		var dh := _new_dh()
		var center := Vector2i(rng.randi_range(-200, 200), rng.randi_range(-200, 200))
		var radius := rng.randi_range(30, 160)
		dh.radius_chunks = radius
		_fill_sections(dh, rng, center, radius)
		_add_retirees(dh, rng, center + Vector2i(rng.randi_range(-12, 12), rng.randi_range(-12, 12)), radius, 60)
		for i in 300:
			var c := center + Vector2i(rng.randi_range(-radius, radius), rng.randi_range(-radius, radius))
			if rng.randf() < 0.6:
				var ch := FakeChunk.new()
				ch.cx = c.x
				ch.cy = c.y
				dh._mem_chunks[c] = ch
		for round_i in 4:
			for entry: Dictionary in dh._retiring:
				var old_r: bool = dh._retiree_ready_scan(entry["rect"])
				var new_r: bool = dh._retiree_ready_indexed(entry)
				var new_again: bool = dh._retiree_ready_indexed(entry)  # with the remembered blocker
				cases += 1
				if old_r != new_r or new_r != new_again:
					check(false, "retire lookup layout %d round %d key %s: old %s new %s again %s" % [layout, round_i, entry["key"], old_r, new_r, new_again])
			for i in 400:
				var c := center + Vector2i(rng.randi_range(-radius, radius), rng.randi_range(-radius, radius))
				dh.retire_index = true
				var a: bool = dh.has_mesh_for_chunk(c)
				dh.retire_index = false
				var b: bool = dh.has_mesh_for_chunk(c)
				mesh_cases += 1
				if a != b:
					check(false, "has_mesh_for_chunk %s layout %d: index %s walk %s" % [c, layout, a, b])
			# Flags change between rounds (builds finish, sections start building).
			for k: Variant in dh._sections:
				if rng.randf() < 0.3:
					_rand_flags(dh._sections[k], rng)
	print("dh_sections_test: retire lookup %d cases, has_mesh_for_chunk %d chunks" % [cases, mesh_cases])

	# µs at ~1000 sections / 80 retiring nodes: the old per-frame scan vs the indexed one (first and again).
	var dhb := _new_dh()
	var r := 160
	while DistantHorizon.ring_sections(Vector2i.ZERO, r, 0, "medium", "balanced").size() < 1000 and r < 512:
		r += 16
	dhb.radius_chunks = r
	var rngb := RandomNumberGenerator.new()
	rngb.seed = 99
	_fill_sections(dhb, rngb, Vector2i.ZERO, r)
	for k: Variant in dhb._sections:  # mostly built, as a real base: few blockers
		var st: Object = dhb._sections[k]
		if rngb.randf() < 0.9:
			st.node = _node()
	_add_retirees(dhb, rngb, Vector2i(10, -6), r, 80)
	var t0 := Time.get_ticks_usec()
	for entry: Dictionary in dhb._retiring:
		dhb._retiree_ready_scan(entry["rect"])
	var us_old := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for entry: Dictionary in dhb._retiring:
		dhb._retiree_ready_indexed(entry)
	var us_new := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for entry: Dictionary in dhb._retiring:
		dhb._retiree_ready_indexed(entry)
	var us_again := Time.get_ticks_usec() - t0
	dhb._gc_pending = false
	t0 = Time.get_ticks_usec()
	dhb._gc_retiring()
	var us_idle := Time.get_ticks_usec() - t0
	print("dh_sections_test: %d sections / %d retiring: old scan %d µs a frame, indexed %d µs (again %d, idle frame %d)"
		% [dhb._sections.size(), dhb._retiring.size(), us_old, us_new, us_again, us_idle])


# --- the two instances driven alike ---

func _snapshot(dh: Node3D) -> String:
	var parts: Array = []
	for e: Dictionary in dh._retiring:
		parts.append("R%s:%s" % [e["key"], (e["node"] as MeshInstance3D).visible])
	parts.sort()
	var keys: Array = dh._sections.keys()
	keys.sort()
	for k: Variant in keys:
		var st: Object = dh._sections[k]
		var nd: Variant = st.node
		parts.append("S%s:%s" % [k, "-" if nd == null else str((nd as MeshInstance3D).visible)])
	return ",".join(parts)


func _frame(dh: Node3D) -> void:
	dh._tick_pending_masks()
	dh._tick_mask_fades(0.1)
	dh._update_lod0_visibility()
	dh._poll_and_install_meshes(false)
	dh._gc_retiring()
	if dh._lod0_vis_dirty:
		dh._update_lod0_visibility()


func _test_sequence() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 31337
	var a := _new_dh()  # new ways
	var b := _new_dh()  # old ways
	b.retire_index = false
	b.vis_incremental = false
	for dh: Node3D in [a, b]:
		dh.radius_chunks = 64
	var center := Vector2i(3, -2)
	var pending: Array = []  # [key, serial_a, serial_b, with_mesh, mask]
	var steps := 600
	var freed_any := 0
	var hidden_seen := 0
	var mesh_checks := 0
	for dh: Node3D in [a, b]:
		dh._sync_sections(center)
	for s in steps:
		var r := rng.randf()
		if r < 0.08:
			center += Vector2i(rng.randi_range(-12, 12), rng.randi_range(-12, 12))
			for dh: Node3D in [a, b]:
				dh._sync_sections(center)
		elif r < 0.30:
			# A level-0 section's chunks loaded or unloaded together, or one chunk.
			var c0 := center + Vector2i(rng.randi_range(-20, 20), rng.randi_range(-20, 20))
			var do_load := rng.randf() < 0.65
			var instant := rng.randf() < 0.3
			var whole := rng.randf() < 0.6
			var base := Vector2i(c0.x >> 2 << 2, c0.y >> 2 << 2)
			for dy in (4 if whole else 1):
				for dx in (4 if whole else 1):
					var c := (base + Vector2i(dx, dy)) if whole else c0
					for dh: Node3D in [a, b]:
						dh.set_chunk_loaded(c, do_load, instant)
		elif r < 0.42:
			var c := center + Vector2i(rng.randi_range(-60, 60), rng.randi_range(-60, 60))
			for dh: Node3D in [a, b]:
				var ch := FakeChunk.new()
				ch.cx = c.x
				ch.cy = c.y
				dh.set_chunk(ch)
		elif r < 0.70:
			# A build dispatched (as _dispatch_sections leaves it).
			var keys: Array = a._sections.keys()
			keys.sort()
			var cands: Array = []
			for k: Variant in keys:
				var st: Object = a._sections[k]
				if st.dirty and st.has_data and not st.building:
					cands.append(k)
			if not cands.is_empty():
				var k: Vector3i = cands[rng.randi_range(0, cands.size() - 1)]
				var sb: Object = b._sections.get(k)
				check(sb != null and sb.dirty and sb.has_data and not sb.building, "step %d: section %s alike in both" % [s, k])
				if sb != null:
					var sa: Object = a._sections[k]
					sa.dirty = false
					sa.building = true
					sb.dirty = false
					sb.building = true
					pending.append([k, sa.serial, sb.serial, rng.randf() < 0.85, rng.randi() & 0xffff])
		elif r < 0.97:
			if not pending.is_empty():
				var p: Array = pending.pop_at(rng.randi_range(0, pending.size() - 1))
				for i in 2:
					var dh: Node3D = [a, b][i]
					var job := LodMesher.new()
					job.key = p[0]
					job.serial = int(p[1 + i])
					job.chunk_mask = int(p[4])
					if bool(p[3]):
						job.mesh = ArrayMesh.new()
						job.tri_count = 12
					dh._ready_meshes.append(job)
		else:
			for dh: Node3D in [a, b]:
				dh.finish_mask_fades()
		var n_ret_before: int = a._retiring.size()
		for dh: Node3D in [a, b]:
			_frame(dh)
		if a._retiring.size() < n_ret_before:
			freed_any += 1
		var sa_txt := _snapshot(a)
		var sb_txt := _snapshot(b)
		if sa_txt != sb_txt:
			check(false, "step %d: instances differ\n new: %s\n old: %s" % [s, sa_txt.left(600), sb_txt.left(600)])
			break
		check(not a._lod0_vis_dirty and not b._lod0_vis_dirty, "step %d: visibility pass done" % s)
		hidden_seen += sa_txt.count(":false")
		for i in 20:
			var c := center + Vector2i(rng.randi_range(-70, 70), rng.randi_range(-70, 70))
			mesh_checks += 1
			if a.has_mesh_for_chunk(c) != b.has_mesh_for_chunk(c):
				check(false, "step %d: has_mesh_for_chunk %s differs" % [s, c])
	check(freed_any > 0 and hidden_seen > 0, "sequence exercised freeing (%d) and hidden nodes (%d)" % [freed_any, hidden_seen])
	print("dh_sections_test: sequence %d steps alike (retirees freed in %d, hidden node-steps %d, %d has_mesh checks)"
		% [steps, freed_any, hidden_seen, mesh_checks])


# --- want scan ---

## A Distant Horizon with `n` random sections over random chunks, charted runs, stale/missing/requested chunks
## and a fake disk cache; the same for the same seed.
func _scan_state(sd: int, n: int, map_old: bool) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = sd
	var dh := _new_dh()
	dh.map_old = map_old
	dh.sub_scan_old_budget_usec = 1000000000  # the reference: the old scan never cut short by its clock
	var cache := FakeCache.new()
	dh._cache = cache
	dh._cache_configured = true
	for ry in range(-2, 2):
		for rx in range(-2, 2):
			var rg := Vector2i(rx, ry)
			if rng.randf() < 0.5:
				dh._cached_region_revs[rg] = 1
				if rng.randf() < 0.6:
					cache.loaded[rg] = true
	var sts: Array = []
	var used := {}
	while sts.size() < n:
		var level := rng.randi_range(0, 2)
		var sec := int(DistantHorizon.SECTION_CHUNKS[level])
		var span := 24 / sec + 1
		var k := Vector3i(level, rng.randi_range(-span, span - 1), rng.randi_range(-span, span - 1))
		if used.has(k):
			continue
		used[k] = true
		var st := DistantHorizon.SectionState.new()
		st.key = k
		st.level = level
		st.sx = k.y
		st.sy = k.z
		st.sec_chunks = sec
		st.cell_tiles = [4.0, 8.0, 32.0, 64.0, 128.0][rng.randi_range(0, 4)]
		st.complete = false
		st.needs_missing_scan = true
		sts.append(st)
		dh._sections[k] = st
	dh._charted_known = rng.randf() < 0.85
	for cy in range(-30, 30):
		var runs := PackedInt32Array()
		var x := -30
		while x < 30:
			var a := x + rng.randi_range(0, 6)
			var b := a + rng.randi_range(1, 12)
			runs.append_array([a, b])
			x = b + 1
		if rng.randf() < 0.9:
			dh._charted_rows[cy] = runs
		for i in 3:
			var c := Vector2i(rng.randi_range(-30, 29), cy)
			dh._charted_extra[c] = true
			if map_old:
				dh._charted[c] = true
		if map_old:
			for i in range(0, runs.size(), 2):
				for cx in range(runs[i], runs[i + 1]):
					dh._charted[Vector2i(cx, cy)] = true
	for cy in range(-30, 30):
		for cx in range(-30, 30):
			var c := Vector2i(cx, cy)
			var rr := rng.randf()
			if rr < 0.35:
				var ch := FakeChunk.new()
				ch.cx = cx
				ch.cy = cy
				ch.res = [1, 4, 8, 16, 32, 64][rng.randi_range(0, 5)]
				dh._mem_chunks[c] = ch
			elif rr < 0.45:
				var ch2 := FakeChunk.new()
				ch2.cx = cx
				ch2.cy = cy
				ch2.res = [4, 32][rng.randi_range(0, 1)]
				cache.disk[c] = ch2
			if rng.randf() < 0.04:
				dh._stale_chunks[c] = true
			if rng.randf() < 0.04:
				dh._missing_chunks[c] = true
			if rng.randf() < 0.03:
				dh._requested_chunks[c] = 1000 if rng.randf() < 0.5 else 100000  # one in cooldown, one long ago
	return [dh, sts]


## Calls the scan until it asks for nothing and no section waits half-scanned; the chunks asked for (with
## their res) and every section's flags after.
func _drain(dh: Node3D, sts: Array, missing_only: bool, fixed_res: int) -> Array:
	var now := 105000
	var picks: Array = []
	var calls := 0
	var round_added := 0
	for it in 3000:
		var bucket: Array = []
		for st: Object in sts:
			if st.complete:
				continue
			bucket.append([true, false, st.level, DistantHorizon._snap_res(st.cell_tiles), 0.0, st])
		var res: Array = dh._collect_want_batch(bucket, missing_only, fixed_res, now)
		calls += 1
		var batch: Array = res[1]
		for p: Variant in batch:
			picks.append("%d:%d,%d" % [int(res[0]), int(p[0]), int(p[1])])
		round_added += batch.size()
		# A round: from no section half-scanned and no resume point to the same again (each call of the
		# old scan is one); drained when a whole round asks for nothing.
		var cursor: bool = not (dh._scan_resume as Dictionary).is_empty()
		for st: Object in sts:
			if st.scan_row > 0:
				cursor = true
		if not cursor:
			if round_added == 0:
				break
			round_added = 0
	picks.sort()
	var flags: Array = []
	for st: Object in sts:
		flags.append("%s:%s/%s/%d" % [st.key, st.complete, st.needs_missing_scan, st.next_sub_msec])
	return [picks, flags, calls]


func _test_sub_scan() -> void:
	var cases := 0
	var picks_n := 0
	var resumed_calls := 0
	for sd in 10:
		var map_old := sd % 3 == 2
		for mode in 3:
			var missing_only := mode < 2
			var fixed_res: int = [16, 32, -1][mode]
			var o: Array = _scan_state(1000 + sd, 18, map_old)
			(o[0] as Node3D).sub_scan_old = true
			var ro := _drain(o[0], o[1], missing_only, fixed_res)
			for budget: int in [1000000000, DistantHorizon.SUB_SCAN_ROW_BUDGET_USEC]:
				var nw: Array = _scan_state(1000 + sd, 18, map_old)
				(nw[0] as Node3D).sub_scan_budget_usec = budget
				var rn := _drain(nw[0], nw[1], missing_only, fixed_res)
				cases += 1
				check(ro[0] == rn[0], "sub scan sd %d mode %d budget %d: asks differ (%d vs %d)" % [sd, mode, budget, (ro[0] as Array).size(), (rn[0] as Array).size()])
				check(ro[1] == rn[1], "sub scan sd %d mode %d budget %d: flags differ\n old %s\n new %s" % [sd, mode, budget, ro[1], rn[1]])
			picks_n += (ro[0] as Array).size()
			# One section at a time, budget 0: one block row a call, resumed from the cursor.
			for si in 4:
				var o1: Array = _scan_state(2000 + sd * 10 + si, 1, map_old)
				(o1[0] as Node3D).sub_scan_old = true
				var r1o := _drain(o1[0], o1[1], missing_only, fixed_res)
				var n1: Array = _scan_state(2000 + sd * 10 + si, 1, map_old)
				(n1[0] as Node3D).sub_scan_budget_usec = 0
				var r1n := _drain(n1[0], n1[1], missing_only, fixed_res)
				resumed_calls += int(r1n[2])
				cases += 1
				check(r1o[0] == r1n[0] and r1o[1] == r1n[1], "resumed scan sd %d/%d mode %d: old %s %s new %s %s" % [sd, si, mode, r1o[0], r1o[1], r1n[0], r1n[1]])
	print("dh_sections_test: want scan %d cases alike (%d chunks asked in the old drains, %d calls one row at a time)" % [cases, picks_n, resumed_calls])

	# µs of one full scan both ways (no budget stop), 18 sections.
	var o2: Array = _scan_state(77, 18, false)
	(o2[0] as Node3D).sub_scan_old = true
	var n2: Array = _scan_state(77, 18, false)
	(n2[0] as Node3D).sub_scan_budget_usec = 1000000000
	var t0 := Time.get_ticks_usec()
	_drain(o2[0], o2[1], false, -1)
	var us_old := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	_drain(n2[0], n2[1], false, -1)
	var us_new := Time.get_ticks_usec() - t0
	print("dh_sections_test: want scan drain (18 sections) old %d µs, new %d µs" % [us_old, us_new])


## (--dh-cache-slice=on|off) lodr queueing (1 region/frame drain) + direct 16x16 erase parity vs legacy O(N) scan.
func _test_dh_cache_slice_invalidation() -> void:
	var was_slice: bool = DistantHorizon.cache_slice
	var populate := func(dh: Node3D) -> void:
		for rx in 4:
			var r := Vector2i(rx, 0)
			dh._known_region_revs[r] = 1
			dh._cached_region_revs[r] = 1
			for dy in [0, 7, 15]:
				for dx in [0, 8, 15]:
					var c := Vector2i(rx * 16 + dx, dy)
					dh._mem_chunks[c] = true
					dh._requested_chunks[c] = 100
					dh._missing_chunks[c] = true
					dh._in_flight[c] = 100
					dh._baked_sig[c] = Vector3i(1, 0, 0)
		# Outside-region chunk that must remain untouched
		var keep := Vector2i(99, 99)
		dh._mem_chunks[keep] = true
		dh._requested_chunks[keep] = 100
		dh._missing_chunks[keep] = true
		dh._in_flight[keep] = 100
		dh._baked_sig[keep] = Vector3i(1, 0, 0)

	var lodr_msg := {"t": "lodr", "l": [0, 0, 2, 1, 0, 2, 2, 0, 2, 3, 0, 1]}

	DistantHorizon.cache_slice = false
	var dh_old := _new_dh()
	populate.call(dh_old)
	dh_old.handle(lodr_msg)
	check(dh_old._pending_invalidations.is_empty(), "dh_cache_slice=off: invalidates immediately without queueing")

	DistantHorizon.cache_slice = true
	var dh_new := _new_dh()
	populate.call(dh_new)
	dh_new.handle(lodr_msg)
	check(dh_new._pending_invalidations.size() == 3, "dh_cache_slice=on: queued 3 changed regions (%d)" % dh_new._pending_invalidations.size())
	check(dh_new._stale_chunks.is_empty(), "dh_cache_slice=on: nothing invalidated before drain")
	# Duplicate lodr with newer rev updates queued entry in place
	dh_new.handle({"t": "lodr", "l": [1, 0, 3]})
	check(dh_new._pending_invalidations.size() == 3, "dh_cache_slice=on: duplicate region updates in place")
	DistantHorizon.cache_slice = false
	dh_old.handle({"t": "lodr", "l": [1, 0, 3]})
	DistantHorizon.cache_slice = true
	# Drain 1 region per frame
	dh_new._drain_pending_invalidations()
	check(dh_new._pending_invalidations.size() == 2, "dh_cache_slice=on: 1 region drained per call (2 left)")
	dh_new._drain_pending_invalidations()
	check(dh_new._pending_invalidations.size() == 1, "dh_cache_slice=on: 1 region drained per call (1 left)")
	dh_new._drain_pending_invalidations()
	check(dh_new._pending_invalidations.is_empty(), "dh_cache_slice=on: queue empty after 3 drains")

	check(dh_new._stale_chunks == dh_old._stale_chunks, "dh_cache_slice parity: _stale_chunks match")
	check(dh_new._requested_chunks == dh_old._requested_chunks, "dh_cache_slice parity: _requested_chunks match")
	check(dh_new._missing_chunks == dh_old._missing_chunks, "dh_cache_slice parity: _missing_chunks match")
	check(dh_new._in_flight == dh_old._in_flight, "dh_cache_slice parity: _in_flight match")
	check(dh_new._baked_sig == dh_old._baked_sig, "dh_cache_slice parity: _baked_sig match")
	check(dh_new._cached_region_revs == dh_old._cached_region_revs, "dh_cache_slice parity: _cached_region_revs match")
	check(dh_new._requested_chunks.has(Vector2i(99, 99)), "dh_cache_slice parity: outside chunk untouched")

	# _clear_sections() clears pending invalidations
	dh_new.handle({"t": "lodr", "l": [3, 0, 9]})
	check(dh_new._pending_invalidations.size() == 1, "dh_cache_slice: queued before _clear_sections")
	dh_new._clear_sections()
	check(dh_new._pending_invalidations.is_empty(), "dh_cache_slice: _clear_sections clears pending invalidations")

	DistantHorizon.cache_slice = was_slice
	print("dh_sections_test: --dh-cache-slice invalidation parity checked")


class FakePal extends RefCounted:
	var tile_colors := PackedColorArray([Color(0.2, 0.4, 0.2), Color(0.1, 0.3, 0.7)])
	var tile_kind := PackedByteArray([0, 1])
	var tile_rough := PackedFloat32Array([0.9, 0.2])
	var ent_top_colors := PackedColorArray([Color.BLACK, Color(0.6, 0.6, 0.6)])
	var ent_side_colors := PackedColorArray([Color.BLACK, Color(0.4, 0.4, 0.4)])
	var ent_heights := PackedFloat32Array([0.0, 2.5])
	var ent_metal := PackedFloat32Array([0.0, 0.4])
	var ent_rough := PackedFloat32Array([0.8, 0.5])
	var ent_cat := PackedByteArray([0, 1])
	var ent_glow := PackedByteArray([0, 0])
	var ent_seat := PackedByteArray([0, 0])


func _test_spike_slice_and_worker_aabb() -> void:
	# 1. --dh-spike-slice defaults on and respects CLI override
	var dh_cli := _new_dh()
	check(bool(dh_cli.get("spike_slice")), "--dh-spike-slice on by default")
	var ov_off: Dictionary = DistantHorizon.cli_override(PackedStringArray(["--dh-spike-slice=off"]))
	check(ov_off.has("spike_slice") and not bool(ov_off["spike_slice"]), "--dh-spike-slice=off turns it off")
	var ov_none: Dictionary = DistantHorizon.cli_override(PackedStringArray())
	check(not ov_none.has("spike_slice"), "no --dh-spike-slice flag: no override")

	# 2. Worker-computed LodMesher.aabb matches ArrayMesh.get_aabb() and flows into GroundHeight.hold_mesh
	var m := LodMesher.new()
	m.palette = FakePal.new()
	m.grid_n = 8
	m.cell_tiles = 4.0
	m.section_origin = Vector2(32.0, 64.0)
	m.tiles = PackedInt32Array()
	m.tiles.resize(64)
	m.tiles.fill(0)
	m.tiles[0] = 1
	m.protos = PackedInt32Array()
	m.protos.resize(64)
	m.protos.fill(0)
	m.protos[10] = 1
	m.flags = PackedByteArray()
	m.flags.resize(64)
	m.flags.fill(15)
	m.run()
	check(m.used_native == 1 and m.tri_count > 0 and m.mesh != null, "dh_spike_slice: LodMesher built mesh")
	check(m.aabb.size != Vector3.ZERO and m.aabb.is_equal_approx(m.mesh.get_aabb()),
		"dh_spike_slice: worker AABB %s matches mesh.get_aabb() %s" % [m.aabb, m.mesh.get_aabb()])
	# Activate GroundHeight watching and install section mesh to verify META_FLAT + META_LOW
	var h_img := Image.create(16, 16, false, Image.FORMAT_RF)
	h_img.fill(Color(2.0, 0.0, 0.0))
	h_img.set_meta(&"lift_range", Vector2(0.0, 2.0))
	var was_async := GroundHeight.async_grid
	GroundHeight.async_grid = false
	GroundHeight.set_field(h_img, Vector2(-64.0, -64.0), 8.0)
	var dh_inst := _new_dh()
	dh_inst.spike_slice = true
	dh_inst._ensure_materials()
	var st := DistantHorizon.SectionState.new()
	st.key = Vector3i(0, 1, 2)
	st.level = 0
	st.sx = 1
	st.sy = 2
	st.sec_chunks = 4
	st.has_data = true
	dh_inst._install_section_mesh(st, m)
	check(st.node != null and st.node.has_meta(GroundHeight.META_FLAT)
		and (st.node.get_meta(GroundHeight.META_FLAT) as AABB).is_equal_approx(m.aabb)
		and bool(st.node.get_meta(GroundHeight.META_LOW, true)) == false,
		"dh_spike_slice: _install_section_mesh passes worker AABB and known_low=0 to GroundHeight")
	GroundHeight.clear()
	GroundHeight.async_grid = was_async

	# 3. Sliced _sync_sections parity against synchronous _sync_sections
	var dh_s := _new_dh()
	var dh_u := _new_dh()
	dh_s.radius_chunks = 96
	dh_u.radius_chunks = 96
	dh_s._sync_sections(Vector2i(0, 0), true)
	dh_u._sync_sections(Vector2i(0, 0), false)
	check(dh_s.sync_pending(), "dh_spike_slice: sliced _sync_sections queues work")
	var slices := 0
	while dh_s.sync_pending() and slices < 200:
		dh_s._drain_pending_sync(0)
		slices += 1
	check(not dh_s.sync_pending() and slices > 1, "dh_spike_slice: sliced sync drained in %d slices" % slices)
	var keys_s: Array = dh_s._sections.keys()
	var keys_u: Array = dh_u._sections.keys()
	keys_s.sort()
	keys_u.sort()
	check(keys_s == keys_u, "dh_spike_slice: initial sliced _sync_sections matches unsliced (%d sections)" % keys_s.size())
	# Move center to test add + update + retire parity
	for dh_x: Node3D in [dh_s, dh_u]:
		for k: Variant in dh_x._sections:
			var sec_st: Object = dh_x._sections[k]
			sec_st.node = _node()
	dh_s._sync_sections(Vector2i(20, -14), true)
	dh_u._sync_sections(Vector2i(20, -14), false)
	var move_slices := 0
	while dh_s.sync_pending() and move_slices < 200:
		dh_s._drain_pending_sync(0)
		move_slices += 1
	keys_s = dh_s._sections.keys()
	keys_u = dh_u._sections.keys()
	keys_s.sort()
	keys_u.sort()
	check(not dh_s.sync_pending() and keys_s == keys_u and dh_s._retiring.size() == dh_u._retiring.size(),
		"dh_spike_slice: moved sliced _sync_sections matches unsliced (%d secs, %d retiring, %d slices)"
		% [keys_s.size(), dh_s._retiring.size(), move_slices])

	# 4. C++ diff_map_runs + sliced _finish_map_runs parity
	var dh_m1 := _new_dh()
	var dh_m2 := _new_dh()
	dh_m1.spike_slice = true
	dh_m2.spike_slice = false
	for dh_m: Node3D in [dh_m1, dh_m2]:
		dh_m.radius_chunks = 64
		dh_m._sync_sections(Vector2i.ZERO, false)
		for k: Variant in dh_m._sections:
			var sst: Object = dh_m._sections[k]
			sst.complete = true
			sst.needs_missing_scan = false
		dh_m._map_pending_rows = {0: PackedInt32Array([0, 4, 4, 8]), 1: PackedInt32Array([2, 6])}
	dh_m1._finish_map_runs(true)
	dh_m2._finish_map_runs(false)
	check(dh_m1.map_flag_pending(), "dh_spike_slice: initial _finish_map_runs(true) queues section flags")
	var mf_slices := 0
	while dh_m1.map_flag_pending() and mf_slices < 200:
		dh_m1._drain_map_flag_queue(0)
		mf_slices += 1
	check(not dh_m1.map_flag_pending() and dh_m1._charted_rows == dh_m2._charted_rows,
		"dh_spike_slice: initial diff_map_runs normalized rows match (%d slices)" % mf_slices)
	# Incremental reveal: mark all complete again, reveal chunks [8..12) on row 0
	for dh_m: Node3D in [dh_m1, dh_m2]:
		for k: Variant in dh_m._sections:
			var sst: Object = dh_m._sections[k]
			sst.complete = true
			sst.needs_missing_scan = false
		dh_m._map_pending_rows = {0: PackedInt32Array([0, 12]), 1: PackedInt32Array([2, 6])}
	dh_m1._finish_map_runs(true)
	dh_m2._finish_map_runs(false)
	while dh_m1.map_flag_pending():
		dh_m1._drain_map_flag_queue(0)
	var flag_diffs := 0
	var flagged_n := 0
	for k: Variant in dh_m1._sections:
		var s1: Object = dh_m1._sections[k]
		var s2: Object = dh_m2._sections[k]
		if s1.complete != s2.complete or s1.needs_missing_scan != s2.needs_missing_scan:
			flag_diffs += 1
		if not s1.complete:
			flagged_n += 1
	check(flag_diffs == 0 and flagged_n > 0,
		"dh_spike_slice: incremental diff_map_runs section flags match legacy (%d flagged, %d diffs)" % [flagged_n, flag_diffs])

	# 5. C++ pack_bake_entities_dict parity against pack_bake_entities(ents.values())
	var ents := {}
	for i in 12:
		var rec := DistantHorizon.BakeRec.new()
		rec.proto_id = i if i > 0 else 0
		rec.pos = Vector2(float(i) + 0.5, float(i) * 2.0 + 0.5)
		rec.dir = (i * 4) % 16
		if i == 3:
			rec.extra = {"gh": 1}
		elif i == 5:
			rec.extra = {"hid": true}
		ents[i] = rec
	var p_arr: Array = DistantHorizon._nat().call("pack_bake_entities", ents.values())
	var p_dict: Array = DistantHorizon._nat().call("pack_bake_entities_dict", ents)
	var p_empty: Array = DistantHorizon._nat().call("pack_bake_entities_dict", {})
	check(p_arr[0] == p_dict[0] and p_arr[1] == p_dict[1] and p_arr[2] == p_dict[2]
		and (p_dict[0] as PackedInt32Array).size() == 9 and (p_empty[0] as PackedInt32Array).is_empty(),
		"dh_spike_slice: pack_bake_entities_dict matches pack_bake_entities (%d packed)" % (p_dict[0] as PackedInt32Array).size())

	# 6. Zero-budget lod_install deferral under spike_slice=true (while urgent handoff still installs)
	var dh_zb := DistantHorizon.new()
	dh_zb.enabled = true
	dh_zb.radius_chunks = 32
	dh_zb.spike_slice = true
	root.add_child(dh_zb)
	dh_zb._ensure_materials()
	dh_zb._sync_sections(Vector2i.ZERO, false)
	var zb_key := Vector3i(0, 0, 0)
	var zb_st: Object = dh_zb._sections[zb_key]
	zb_st.has_data = true
	var zb_job := LodMesher.new()
	zb_job.key = zb_key
	zb_job.serial = zb_st.serial
	zb_job.mesh = ArrayMesh.new()
	zb_job.tri_count = 12
	zb_job.aabb = AABB(Vector3.ZERO, Vector3(128.0, 4.0, 128.0))
	dh_zb._ready_meshes.append(zb_job)
	FrameBudget.reset()
	FrameBudget.spent(&"messages", 50000, 1)  # exhaust frame pool so lod_install grant == 0
	var g0 := int(FrameBudget.grant(&"lod_install"))
	dh_zb._poll_and_install_meshes(false)
	check(g0 == 0 and dh_zb._ready_meshes.size() == 1 and zb_st.node == null,
		"dh_spike_slice: zero lod_install budget (%d) defers non-urgent section mesh" % g0)
	# Marking an overlapping chunk urgent lets handoff mesh install immediately even at budget 0
	dh_zb._handoff_urgent[Vector2i(0, 0)] = Time.get_ticks_msec()
	dh_zb._poll_and_install_meshes(false)
	check(dh_zb._ready_meshes.is_empty() and zb_st.node != null,
		"dh_spike_slice: urgent handoff section installs even when lod_install budget is 0")
	# Rollback: --dh-spike-slice=off restores legacy immediate first-item install at 0 budget
	var zb_key2 := Vector3i(0, 1, 0)
	var zb_st2: Object = dh_zb._sections[zb_key2]
	zb_st2.has_data = true
	var zb_job2 := LodMesher.new()
	zb_job2.key = zb_key2
	zb_job2.serial = zb_st2.serial
	zb_job2.mesh = ArrayMesh.new()
	zb_job2.tri_count = 12
	zb_job2.aabb = AABB(Vector3.ZERO, Vector3(128.0, 4.0, 128.0))
	dh_zb._handoff_urgent.clear()
	dh_zb.spike_slice = false
	dh_zb._ready_meshes.append(zb_job2)
	dh_zb._poll_and_install_meshes(false)
	check(dh_zb._ready_meshes.is_empty() and zb_st2.node != null,
		"dh_spike_slice=off: legacy path installs first non-urgent mesh even when lod_install budget is 0")
	FrameBudget.reset()
	dh_zb.free()

	# 7. --dh-spike-slice=off legacy _install_section_mesh fallback (no known AABB passed)
	var h_img_off := Image.create(16, 16, false, Image.FORMAT_RF)
	h_img_off.fill(Color(2.0, 0.0, 0.0))
	h_img_off.set_meta(&"lift_range", Vector2(0.0, 2.0))
	var was_async_off := GroundHeight.async_grid
	GroundHeight.async_grid = false
	GroundHeight.set_field(h_img_off, Vector2(-64.0, -64.0), 8.0)
	var dh_inst_off := _new_dh()
	dh_inst_off.spike_slice = false
	dh_inst_off._ensure_materials()
	var st_off := DistantHorizon.SectionState.new()
	st_off.key = Vector3i(0, 2, 2)
	st_off.level = 0
	st_off.sx = 2
	st_off.sy = 2
	st_off.sec_chunks = 4
	st_off.has_data = true
	dh_inst_off._install_section_mesh(st_off, m)
	check(st_off.node != null and st_off.node.has_meta(GroundHeight.META_FLAT)
		and (st_off.node.get_meta(GroundHeight.META_FLAT) as AABB).is_equal_approx(m.mesh.get_aabb()),
		"dh_spike_slice=off: legacy _install_section_mesh falls back to mesh.get_aabb() cleanly")
	GroundHeight.clear()
	GroundHeight.async_grid = was_async_off

	# 8. diff_map_runs edge cases: empty, overlapping, unsorted, duplicate, degenerate, shrinking, removed row, negative coords
	var dh_e1 := _new_dh()
	var dh_e2 := _new_dh()
	dh_e1.spike_slice = true
	dh_e2.spike_slice = false
	for dh_e: Node3D in [dh_e1, dh_e2]:
		dh_e.radius_chunks = 64
		dh_e._sync_sections(Vector2i.ZERO, false)
	var map_cases: Array = [
		# Initial load with overlapping, unsorted, duplicate, touching, empty rows, and negative coordinates
		{
			0: PackedInt32Array([8, 12, 0, 6, 3, 10, 0, 6]),
			-1: PackedInt32Array([-5, 2, -12, -3, -12, -3]),
			-5: PackedInt32Array([-16, -8, -8, -4]),
			3: PackedInt32Array(),
		},
		# Shrinking runs + removed row (-5 dropped) + unchanged row -> zero newly charted chunks
		{
			0: PackedInt32Array([2, 8]),
			-1: PackedInt32Array([-10, -4]),
		},
		# Expanding into negative & positive chunks with overlapping + duplicate + degenerate runs
		{
			0: PackedInt32Array([2, 8, 8, 16, 12, 16, 4, 4]),
			-1: PackedInt32Array([-10, -4, -18, -9]),
			-17: PackedInt32Array([-20, -10, -15, -5]),
		},
		# Completely empty pending_rows
		{},
	]
	for ci in map_cases.size():
		var case_rows: Dictionary = map_cases[ci]
		for dh_e: Node3D in [dh_e1, dh_e2]:
			for k: Variant in dh_e._sections:
				var sst: Object = dh_e._sections[k]
				sst.complete = true
				sst.needs_missing_scan = false
			var dup_rows := {}
			for rk: Variant in case_rows:
				dup_rows[rk] = (case_rows[rk] as PackedInt32Array).duplicate()
			dh_e._map_pending_rows = dup_rows
		dh_e1._finish_map_runs(true)
		dh_e2._finish_map_runs(false)
		var g_mf := 0
		while dh_e1.map_flag_pending() and g_mf < 500:
			dh_e1._drain_map_flag_queue(0)
			g_mf += 1
		var e_diffs := 0
		var e_flagged := 0
		for k: Variant in dh_e1._sections:
			var s1: Object = dh_e1._sections[k]
			var s2: Object = dh_e2._sections[k]
			if s1.complete != s2.complete or s1.needs_missing_scan != s2.needs_missing_scan:
				e_diffs += 1
			if not s1.complete:
				e_flagged += 1
		check(not dh_e1.map_flag_pending() and dh_e1._charted_rows == dh_e2._charted_rows and e_diffs == 0,
			"dh_spike_slice: diff_map_runs edge case %d matches legacy (flagged=%d, diffs=%d)" % [ci, e_flagged, e_diffs])
		if ci == 1 or ci == 3:
			check(e_flagged == 0, "dh_spike_slice: shrinking/empty diff_map_runs case %d flags 0 sections (%d)" % [ci, e_flagged])
	# Direct C++ diff_map_runs deduplication check (two new runs hitting the same section appear once)
	var direct_diff: Array = DistantHorizon._nat().call("diff_map_runs",
		{0: PackedInt32Array([0, 2, 2, 4]), 1: PackedInt32Array([0, 4])},
		{}, true, dh_e1._sections)
	var direct_aff: Array = direct_diff[1]
	var uniq_aff := {}
	for ak: Variant in direct_aff:
		uniq_aff[ak] = true
	check(direct_aff.size() == uniq_aff.size() and not direct_aff.is_empty(),
		"dh_spike_slice: diff_map_runs deduplicates affected section keys (%d == %d)" % [direct_aff.size(), uniq_aff.size()])

	# 9. pack_bake_entities_dict edge cases (tg filtered, null/non-object skipped, parity with pack_bake_entities)
	var ents_edge := {}
	var r_ok := DistantHorizon.BakeRec.new()
	r_ok.proto_id = 7
	r_ok.pos = Vector2(-3.5, 4.5)
	r_ok.dir = 12
	var r_tg := DistantHorizon.BakeRec.new()
	r_tg.proto_id = 8
	r_tg.extra = {"tg": 1}
	var r_zero := DistantHorizon.BakeRec.new()
	r_zero.proto_id = 0
	ents_edge[1] = r_ok
	ents_edge[2] = r_tg
	ents_edge[3] = r_zero
	ents_edge[4] = null
	ents_edge[5] = "not_an_object"
	var pe_arr: Array = DistantHorizon._nat().call("pack_bake_entities", ents_edge.values())
	var pe_dict: Array = DistantHorizon._nat().call("pack_bake_entities_dict", ents_edge)
	check(pe_arr[0] == pe_dict[0] and pe_arr[1] == pe_dict[1] and pe_arr[2] == pe_dict[2]
		and (pe_dict[0] as PackedInt32Array) == PackedInt32Array([7]),
		"dh_spike_slice: pack_bake_entities_dict filters tg/zero/null/non-object identically to pack_bake_entities")

	# 10. LodData.LodPalette.snapshot pre_sample_meshes=true vs false parity
	var p_db := ProtoDB.new()
	p_db.add_tiles([[1, "grass-1", 80, 120, 60]])
	p_db.add_entities([[1, "__dh_test_custom_box__", "assembling-machine", -1.5, -1.5, 1.5, 1.5, 180, 90, 40, 3, 3]])
	var test_mesh := BoxMesh.new()
	test_mesh.size = Vector3(2.0, 1.8, 2.0)
	var test_mat := StandardMaterial3D.new()
	test_mat.albedo_color = Color(0.7, 0.35, 0.2, 1.0)
	test_mat.metallic = 0.6
	test_mat.roughness = 0.4
	test_mesh.material = test_mat
	var had_cached := ModelLibrary._cache.has("__dh_test_custom_box__")
	var prev_cached: Variant = ModelLibrary._cache.get("__dh_test_custom_box__")
	ModelLibrary._cache["__dh_test_custom_box__"] = test_mesh
	var snap_off: Dictionary = LodData.LodPalette.snapshot(p_db, {}, true, false)
	var snap_on: Dictionary = LodData.LodPalette.snapshot(p_db, {}, true, true)
	var pal_off := LodData.LodPalette.from_snapshot(snap_off)
	var pal_on := LodData.LodPalette.from_snapshot(snap_on)
	if had_cached:
		ModelLibrary._cache["__dh_test_custom_box__"] = prev_cached
	else:
		ModelLibrary._cache.erase("__dh_test_custom_box__")
	check(pal_off.ent_top_colors == pal_on.ent_top_colors
		and pal_off.ent_side_colors == pal_on.ent_side_colors
		and pal_off.ent_heights == pal_on.ent_heights
		and pal_off.ent_metal == pal_on.ent_metal
		and pal_off.ent_rough == pal_on.ent_rough,
		"dh_spike_slice: LodPalette pre_sample_meshes=true matches legacy snapshot=false bit-for-bit")
	print("dh_sections_test: --dh-spike-slice & worker AABB parity checked")


func _make_ready_job(dh: Node3D, key: Vector3i, serial_override := -1) -> LodMesher:
	var st: Object = dh._sections[key]
	st.has_data = true
	var job := LodMesher.new()
	job.key = key
	job.serial = st.serial if serial_override < 0 else serial_override
	job.mesh = ArrayMesh.new()
	job.tri_count = 12
	job.aabb = AABB(Vector3.ZERO, Vector3(128.0, 4.0, 128.0))
	return job


func _make_urgent_dh(ord_key: Vector3i, urg_key: Vector3i) -> Node3D:
	var dh := _new_dh()
	dh.radius_chunks = 32
	dh.spike_slice = true
	root.add_child(dh)
	dh._ensure_materials()
	dh._sync_sections(Vector2i.ZERO, false)
	var urg_st: Object = dh._sections[urg_key]
	if urg_st != null:
		dh._handoff_urgent[Vector2i(urg_st.sx * urg_st.sec_chunks, urg_st.sy * urg_st.sec_chunks)] = Time.get_ticks_msec()
	assert(dh._sections.has(ord_key) and dh._sections.has(urg_key))
	return dh


func _test_urgent_handoff_selection() -> void:
	var ord_key := Vector3i(0, 0, 0)
	var urg_key := Vector3i(0, 1, 0)
	FrameBudget.reset()
	FrameBudget.spent(&"messages", 50000, 1)
	var g0 := int(FrameBudget.grant(&"lod_install"))

	# 1. Ordinary before urgent at budget 0: must install the urgent mesh and leave ordinary waiting.
	var dh1 := _make_urgent_dh(ord_key, urg_key)
	var ord_st1: Object = dh1._sections[ord_key]
	var urg_st1: Object = dh1._sections[urg_key]
	var ord_job1 := _make_ready_job(dh1, ord_key)
	var urg_job1 := _make_ready_job(dh1, urg_key)
	dh1._ready_meshes = [ord_job1, urg_job1]
	dh1._poll_and_install_meshes(false)
	check(g0 == 0 and urg_st1.node != null and ord_st1.node == null
		and dh1._ready_meshes.size() == 1 and dh1._ready_meshes[0] == ord_job1,
		"urgent handoff (ordinary-before-urgent): installs urgent job, leaves ordinary waiting (g=%d urg=%s ord=%s rem=%d)"
		% [g0, urg_st1.node != null, ord_st1.node != null, dh1._ready_meshes.size()])
	dh1.free()

	# 2. Urgent before ordinary at budget 0: installs urgent and leaves ordinary waiting.
	var dh2 := _make_urgent_dh(ord_key, urg_key)
	var ord_st2: Object = dh2._sections[ord_key]
	var urg_st2: Object = dh2._sections[urg_key]
	var ord_job2 := _make_ready_job(dh2, ord_key)
	var urg_job2 := _make_ready_job(dh2, urg_key)
	dh2._ready_meshes = [urg_job2, ord_job2]
	dh2._poll_and_install_meshes(false)
	check(urg_st2.node != null and ord_st2.node == null
		and dh2._ready_meshes.size() == 1 and dh2._ready_meshes[0] == ord_job2,
		"urgent handoff (urgent-before-ordinary): installs urgent job, leaves ordinary waiting")
	dh2.free()

	# 3. Stale urgent job alone + ordinary job at budget 0: installs neither.
	var dh3 := _make_urgent_dh(ord_key, urg_key)
	var ord_st3: Object = dh3._sections[ord_key]
	var urg_st3: Object = dh3._sections[urg_key]
	var ord_job3 := _make_ready_job(dh3, ord_key)
	var stale_urg3 := _make_ready_job(dh3, urg_key, urg_st3.serial + 99)
	dh3._ready_meshes = [ord_job3, stale_urg3]
	dh3._poll_and_install_meshes(false)
	check(urg_st3.node == null and ord_st3.node == null and dh3._ready_meshes.size() == 2,
		"urgent handoff (stale urgent only): installs neither ordinary nor stale urgent at budget 0")

	# 4. Stale urgent job before current urgent job + ordinary at budget 0: skips stale, installs current urgent.
	var cur_urg3 := _make_ready_job(dh3, urg_key)
	dh3._ready_meshes = [ord_job3, stale_urg3, cur_urg3]
	dh3._poll_and_install_meshes(false)
	check(urg_st3.node != null and ord_st3.node == null
		and dh3._ready_meshes.size() == 2 and dh3._ready_meshes.has(ord_job3) and dh3._ready_meshes.has(stale_urg3),
		"urgent handoff (stale before current): installs current urgent, keeps ordinary and stale waiting")
	dh3.free()

	# 5. No urgent work at budget 0: defers ordinary mesh.
	var dh5 := _make_urgent_dh(ord_key, urg_key)
	dh5._handoff_urgent.clear()
	var ord_st5: Object = dh5._sections[ord_key]
	var ord_job5 := _make_ready_job(dh5, ord_key)
	dh5._ready_meshes = [ord_job5]
	dh5._poll_and_install_meshes(false)
	check(ord_st5.node == null and dh5._ready_meshes.size() == 1,
		"urgent handoff (no urgent work): defers ordinary mesh at budget 0")
	dh5.free()

	# 6. Obsolete urgent job must NOT deadlock replacement scheduling across zero-grant cycles.
	var JobPoolRef := preload("res://scripts/world/job_pool.gd")
	var dh6 := _make_urgent_dh(ord_key, urg_key)
	dh6.sample_worker = false
	var p_db6 := ProtoDB.new()
	p_db6.add_tiles([[1, "grass-1", 80, 120, 60]])
	dh6._palette = LodData.LodPalette.from_snapshot(LodData.LodPalette.snapshot(p_db6, {}, true, false))
	var urg_st6: Object = dh6._sections[urg_key]
	var obs_job6 := _make_ready_job(dh6, urg_key)
	urg_st6.building = true
	urg_st6.dirty = false
	dh6._mark_chunk_dirty(urg_st6.sx * urg_st6.sec_chunks, urg_st6.sy * urg_st6.sec_chunks)
	dh6._ready_meshes = [obs_job6]
	for _c in 5:
		FrameBudget.reset()
		FrameBudget.spent(&"messages", 50000, 1)
		dh6._poll_and_install_meshes(false)
		dh6._dispatch_sections([urg_st6])
	var spawned6: bool = dh6._mesh_jobs.size() == 1 and dh6._mesh_jobs[0][1].key == urg_key and dh6._mesh_jobs[0][1].serial == urg_st6.serial
	check(spawned6 and not urg_st6.dirty and urg_st6.building and dh6._ready_meshes == [obs_job6],
		"urgent handoff (obsolete blocks replacement): the scheduler dispatches the replacement at budget 0, the obsolete mesh kept for a section with none yet (jobs=%d dirty=%s bld=%s ready=%d)"
		% [dh6._mesh_jobs.size(), urg_st6.dirty, urg_st6.building, dh6._ready_meshes.size()])
	for entry: Array in dh6._mesh_jobs:
		JobPoolRef.task_finish(int(entry[0]), "dh")
	dh6._mesh_jobs.clear()
	dh6.free()

	# 6b. Same obsolete-blocks-replacement scenario with explicit matching building_serial == obs_job.serial, the
	# section already showing a mesh: the obsolete one has no use and goes.
	var dh6b := _make_urgent_dh(ord_key, urg_key)
	dh6b.sample_worker = false
	dh6b._palette = LodData.LodPalette.from_snapshot(LodData.LodPalette.snapshot(p_db6, {}, true, false))
	var urg_st6b: Object = dh6b._sections[urg_key]
	dh6b._install_section_mesh(urg_st6b, _make_ready_job(dh6b, urg_key))
	dh6b._bump_serial(urg_st6b)
	var obs_job6b := _make_ready_job(dh6b, urg_key)
	urg_st6b.building = true
	urg_st6b.building_serial = obs_job6b.serial
	urg_st6b.dirty = false
	dh6b._mark_chunk_dirty(urg_st6b.sx * urg_st6b.sec_chunks, urg_st6b.sy * urg_st6b.sec_chunks)
	dh6b._ready_meshes = [obs_job6b]
	FrameBudget.reset()
	FrameBudget.spent(&"messages", 50000, 1)
	dh6b._poll_and_install_meshes(false)
	dh6b._dispatch_sections([urg_st6b])
	var spawned6b: bool = dh6b._mesh_jobs.size() == 1 and dh6b._mesh_jobs[0][1].key == urg_key and dh6b._mesh_jobs[0][1].serial == urg_st6b.serial
	check(spawned6b and not urg_st6b.dirty and urg_st6b.building and urg_st6b.building_serial == urg_st6b.serial and dh6b._ready_meshes.is_empty(),
		"urgent handoff (explicit building_serial match): retires obsolete job at budget 0 and dispatches replacement with new serial")
	for entry: Array in dh6b._mesh_jobs:
		JobPoolRef.task_finish(int(entry[0]), "dh")
	dh6b._mesh_jobs.clear()
	dh6b.free()

	# 7. Newer-owner protection: an obsolete job arriving while a newer worker owns the section must NOT clear building.
	var dh7 := _make_urgent_dh(ord_key, urg_key)
	dh7.sample_worker = false
	dh7._palette = LodData.LodPalette.from_snapshot(LodData.LodPalette.snapshot(p_db6, {}, true, false))
	var urg_st7: Object = dh7._sections[urg_key]
	var obs_job7 := _make_ready_job(dh7, urg_key, urg_st7.serial)
	dh7._mark_chunk_dirty(urg_st7.sx * urg_st7.sec_chunks, urg_st7.sy * urg_st7.sec_chunks)
	urg_st7.building = true
	urg_st7.building_serial = urg_st7.serial
	urg_st7.dirty = true
	dh7._ready_meshes = [obs_job7]
	FrameBudget.reset()
	FrameBudget.spent(&"messages", 50000, 1)
	dh7._poll_and_install_meshes(false)
	check(urg_st7.building and urg_st7.building_serial == urg_st7.serial and dh7._ready_meshes.size() == 1,
		"urgent handoff (newer owner, budget 0): obsolete job does not clear newer building owner (bld=%s bser=%d ser=%d ready=%d)"
		% [urg_st7.building, urg_st7.building_serial, urg_st7.serial, dh7._ready_meshes.size()])
	FrameBudget.reset()
	dh7._poll_and_install_meshes(false)
	check(urg_st7.building and urg_st7.building_serial == urg_st7.serial,
		"urgent handoff (newer owner, budget > 0): obsolete job does not clear newer building owner (bld=%s bser=%d ser=%d)"
		% [urg_st7.building, urg_st7.building_serial, urg_st7.serial])
	dh7.free()

	# 8. Leave + immediate re-enter same section key while old worker A is still active in _mesh_jobs.
	# Both completion orders (B-before-A and A-before-B) under both positive and exhausted (0) install budgets,
	# plus B-before-A zero-budget obsolete-B retirement (_retire_blocked_obsolete_ready_meshes).
	var pal8 := LodData.LodPalette.from_snapshot(LodData.LodPalette.snapshot(p_db6, {}, true, false))
	_test_reenter_b_before_a(JobPoolRef, pal8, ord_key, urg_key, false, false)
	_test_reenter_b_before_a(JobPoolRef, pal8, ord_key, urg_key, true, false)
	_test_reenter_b_before_a(JobPoolRef, pal8, ord_key, urg_key, true, true)
	_test_reenter_a_before_b(JobPoolRef, pal8, ord_key, urg_key, false)
	_test_reenter_a_before_b(JobPoolRef, pal8, ord_key, urg_key, true)

	_test_first_mesh_stopgap(ord_key, urg_key)

	FrameBudget.reset()


## Job `job` built for the section, whose data changed during the build (obsolete before it is polled).
func _obsolete_build(dh: Node3D, st: Object) -> LodMesher:
	var job := _make_ready_job(dh, st.key)
	st.building = true
	st.building_serial = job.serial
	st.dirty = false
	dh._mark_chunk_dirty(st.sx * st.sec_chunks, st.sy * st.sec_chunks)
	return job


## 9. A section with no mesh yet draws an obsolete one until its replacement is built, also when that one finished in
## a frame without budget; never one older than what was last built for it (a mesh, or an empty build).
func _test_first_mesh_stopgap(ord_key: Vector3i, urg_key: Vector3i) -> void:
	var dh := _make_urgent_dh(ord_key, urg_key)
	dh._handoff_urgent.clear()
	var st: Object = dh._sections[ord_key]
	dh._ready_meshes = [_obsolete_build(dh, st)]
	_spend_budget(true)
	dh._poll_and_install_meshes(false)
	check(st.node == null and not st.building and st.dirty and dh._ready_meshes.size() == 1,
		"first mesh (budget 0): the section may be rebuilt, its obsolete mesh kept (bld=%s dirty=%s ready=%d)"
		% [st.building, st.dirty, dh._ready_meshes.size()])
	_spend_budget(false)
	dh._poll_and_install_meshes(false)
	check(st.node != null and dh._ready_meshes.is_empty(),
		"first mesh (next frame with budget): the obsolete mesh is drawn (node=%s ready=%d)" % [st.node != null, dh._ready_meshes.size()])
	dh.free()

	# Rebuilt again and again without budget: only the newest finished mesh of the section waits.
	var JobPoolRef := preload("res://scripts/world/job_pool.gd")
	var dh2 := _make_urgent_dh(ord_key, urg_key)
	dh2._handoff_urgent.clear()
	var st2: Object = dh2._sections[ord_key]
	var last: LodMesher = null
	for _i in 4:
		last = _obsolete_build(dh2, st2)
		var tid := int(JobPoolRef.task(func() -> void: pass, JobPoolRef.FAR, "dh test build", last, "dh"))
		dh2._mesh_jobs.append([tid, last])
		_wait_job_done(JobPoolRef, tid)
		_spend_budget(true)
		dh2._poll_and_install_meshes(false)
	check(dh2._ready_meshes == [last] and not st2.building,
		"first mesh (4 rebuilds at budget 0): only the newest waits (ready=%d bld=%s)" % [dh2._ready_meshes.size(), st2.building])
	dh2.free()

	# The replacement came out empty, or with a mesh: the older one polled after it is not drawn.
	for empty: bool in [true, false]:
		var dh3 := _make_urgent_dh(ord_key, urg_key)
		dh3._handoff_urgent.clear()
		var st3: Object = dh3._sections[ord_key]
		var old := _make_ready_job(dh3, ord_key)
		dh3._mark_chunk_dirty(st3.sx * st3.sec_chunks, st3.sy * st3.sec_chunks)
		var newer := _make_ready_job(dh3, ord_key)
		if empty:
			newer.tri_count = 0
		st3.dirty = false
		dh3._install_section_mesh(st3, newer)
		dh3._ready_meshes = [old]
		_spend_budget(false)
		dh3._poll_and_install_meshes(false)
		var drawn: Variant = st3.node.mesh if st3.node != null else null
		check(drawn == (null if empty else newer.mesh) and bool(st3.built_empty) == empty and dh3._ready_meshes.is_empty(),
			"first mesh (replacement built %s): the older mesh is not drawn after it (node=%s empty=%s)"
			% ["empty" if empty else "with a mesh", st3.node != null, st3.built_empty])
		dh3.free()


func _wait_job_done(job_pool_ref: Object, tid: int, timeout_ms: int = 5000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not bool(job_pool_ref.task_done(tid, "dh")):
		if Time.get_ticks_msec() >= deadline:
			return false
		OS.delay_msec(1)
	return true


func _spend_budget(zero_budget: bool) -> void:
	FrameBudget.reset()
	if zero_budget:
		FrameBudget.spent(&"messages", 50000, 1)


func _cleanup_mesh_jobs(dh: Node3D, job_pool_ref: Object) -> void:
	for entry: Array in dh._mesh_jobs:
		job_pool_ref.task_finish(int(entry[0]), "dh")
	dh._mesh_jobs.clear()


func _test_reenter_b_before_a(job_pool_ref: Object, palette: Object, ord_key: Vector3i, urg_key: Vector3i, zero_budget: bool, obsolete_b: bool) -> void:
	var tag := "budget=%s%s" % ["0" if zero_budget else "pos", " obsolete-B" if obsolete_b else ""]
	var dh := _make_urgent_dh(ord_key, urg_key)
	dh.sample_worker = false
	dh._palette = palette
	var st_a: Object = dh._sections[urg_key]
	var lvl: int = int(st_a.level)
	var sx: int = int(st_a.sx)
	var sy: int = int(st_a.sy)
	var sec_chunks: int = int(st_a.sec_chunks)
	var cell_tiles: float = float(st_a.cell_tiles)
	var grid_n: int = int(st_a.grid_n)
	var detail_tier: int = int(st_a.detail_tier)
	var serial_a: int = int(st_a.serial)

	# Leave and immediately re-enter the same section key.
	dh._apply_sync_rem([urg_key, st_a])
	dh._apply_sync_add([urg_key, lvl, sx, sy, sec_chunks, cell_tiles, grid_n, detail_tier, true])
	var st_b: Object = dh._sections[urg_key]
	var serial_b: int = int(st_b.serial)
	st_b.has_data = true
	st_b.dirty = true
	dh._dispatch_sections([st_b])
	var dispatched_b: bool = dh._mesh_jobs.size() == 1
	var tid_b: int = int(dh._mesh_jobs[0][0]) if dispatched_b else -1
	var b_done := dispatched_b and _wait_job_done(job_pool_ref, tid_b)
	check(dispatched_b and b_done and serial_b != serial_a and st_b.building and int(st_b.building_serial) == serial_b,
		"reenter B-before-A (%s): job B dispatched and completed (disp=%s done=%s serA=%d serB=%d bld=%s)"
		% [tag, dispatched_b, b_done, serial_a, serial_b, st_b.building])

	# Keep old job A genuinely active in _mesh_jobs while B completes.
	var sem_a := Semaphore.new()
	var posted_a := false
	var job_a := _make_ready_job(dh, urg_key, serial_a)
	var tid_a: int = int(job_pool_ref.task(func() -> void: sem_a.wait(), job_pool_ref.FAR, "dh test hold A", job_a, "dh"))
	dh._mesh_jobs.insert(0, [tid_a, job_a])

	if obsolete_b:
		dh._mark_chunk_dirty(sx * sec_chunks, sy * sec_chunks)

	_spend_budget(zero_budget)
	dh._poll_and_install_meshes(false)
	var released_ok: bool = (not bool(st_b.building)) and int(st_b.building_serial) == -1
	var installed_or_retired_ok: bool = dh._ready_meshes.is_empty() and (true if obsolete_b else bool(st_b.built_empty))
	var outcome_ok: bool = released_ok and installed_or_retired_ok
	check(outcome_ok,
		"reenter B-before-A (%s): B releases building while old A is active (bld=%s bser=%d empty=%s jobs=%d ready=%d)"
		% [tag, st_b.building, int(st_b.building_serial), st_b.built_empty, dh._mesh_jobs.size(), dh._ready_meshes.size()])

	# Release A and let it finish cleanly without poisoning st_b.
	sem_a.post()
	posted_a = true
	var a_done := _wait_job_done(job_pool_ref, tid_a)
	_spend_budget(zero_budget)
	dh._poll_and_install_meshes(false)
	check(a_done and (not bool(st_b.building)) and int(st_b.building_serial) == -1,
		"reenter B-before-A (%s): old A finishes cleanly (a_done=%s bld=%s bser=%d)"
		% [tag, a_done, st_b.building, int(st_b.building_serial)])

	# Mark dirty and verify replacement C launches.
	if not bool(st_b.dirty):
		dh._mark_chunk_dirty(sx * sec_chunks, sy * sec_chunks)
	dh._dispatch_sections([st_b])
	var spawned_c: bool = dh._mesh_jobs.size() == 1 and dh._mesh_jobs[0][1].key == urg_key and int(dh._mesh_jobs[0][1].serial) == int(st_b.serial)
	check(spawned_c and bool(st_b.building) and int(st_b.building_serial) == int(st_b.serial) and (not bool(st_b.dirty)),
		"reenter B-before-A (%s): replacement C launches (jobs=%d bld=%s bser=%d ser=%d dirty=%s)"
		% [tag, dh._mesh_jobs.size(), st_b.building, int(st_b.building_serial), int(st_b.serial), st_b.dirty])

	if not posted_a:
		sem_a.post()
	_cleanup_mesh_jobs(dh, job_pool_ref)
	dh.free()


func _test_reenter_a_before_b(job_pool_ref: Object, palette: Object, ord_key: Vector3i, urg_key: Vector3i, zero_budget: bool) -> void:
	var tag := "budget=%s" % ("0" if zero_budget else "pos")
	var dh := _make_urgent_dh(ord_key, urg_key)
	dh.sample_worker = false
	dh._palette = palette
	var st_a: Object = dh._sections[urg_key]
	var lvl: int = int(st_a.level)
	var sx: int = int(st_a.sx)
	var sy: int = int(st_a.sy)
	var sec_chunks: int = int(st_a.sec_chunks)
	var cell_tiles: float = float(st_a.cell_tiles)
	var grid_n: int = int(st_a.grid_n)
	var detail_tier: int = int(st_a.detail_tier)
	var serial_a: int = int(st_a.serial)
	st_a.has_data = true
	st_a.dirty = true
	dh._dispatch_sections([st_a])
	var dispatched_a: bool = dh._mesh_jobs.size() == 1
	var tid_a: int = int(dh._mesh_jobs[0][0]) if dispatched_a else -1
	var a_done := dispatched_a and _wait_job_done(job_pool_ref, tid_a)
	check(dispatched_a and a_done,
		"reenter A-before-B (%s): old job A dispatched and completed (disp=%s done=%s)" % [tag, dispatched_a, a_done])

	# Leave and immediately re-enter the same section key while A is waiting to be polled.
	dh._apply_sync_rem([urg_key, st_a])
	dh._apply_sync_add([urg_key, lvl, sx, sy, sec_chunks, cell_tiles, grid_n, detail_tier, true])
	var st_b: Object = dh._sections[urg_key]
	var serial_b: int = int(st_b.serial)
	st_b.has_data = true

	# Hold new job B genuinely active in _mesh_jobs.
	var sem_b := Semaphore.new()
	var posted_b := false
	var job_b := _make_ready_job(dh, urg_key, serial_b)
	var tid_b: int = int(job_pool_ref.task(func() -> void: sem_b.wait(), job_pool_ref.FAR, "dh test hold B", job_b, "dh"))
	dh._mesh_jobs.append([tid_b, job_b])
	st_b.dirty = false
	st_b.building = true
	st_b.building_serial = serial_b

	# Poll A while B is still active: A must NOT clear st_b.building or building_serial.
	_spend_budget(zero_budget)
	dh._poll_and_install_meshes(false)
	check(serial_b != serial_a and bool(st_b.building) and int(st_b.building_serial) == serial_b and dh._mesh_jobs.size() == 1,
		"reenter A-before-B (%s): old A completion preserves active B owner (bld=%s bser=%d serB=%d jobs=%d)"
		% [tag, st_b.building, int(st_b.building_serial), serial_b, dh._mesh_jobs.size()])

	# Release B and let it finish cleanly.
	sem_b.post()
	posted_b = true
	var b_done := _wait_job_done(job_pool_ref, tid_b)
	_spend_budget(zero_budget)
	dh._poll_and_install_meshes(false)
	check(b_done and (not bool(st_b.building)) and int(st_b.building_serial) == -1 and st_b.node != null,
		"reenter A-before-B (%s): B finishes and releases building (b_done=%s bld=%s bser=%d node=%s)"
		% [tag, b_done, st_b.building, int(st_b.building_serial), st_b.node != null])

	# Mark dirty and verify replacement C launches.
	dh._mark_chunk_dirty(sx * sec_chunks, sy * sec_chunks)
	dh._dispatch_sections([st_b])
	var spawned_c: bool = dh._mesh_jobs.size() == 1 and dh._mesh_jobs[0][1].key == urg_key and int(dh._mesh_jobs[0][1].serial) == int(st_b.serial)
	check(spawned_c and bool(st_b.building) and int(st_b.building_serial) == int(st_b.serial) and (not bool(st_b.dirty)),
		"reenter A-before-B (%s): replacement C launches (jobs=%d bld=%s bser=%d ser=%d dirty=%s)"
		% [tag, dh._mesh_jobs.size(), st_b.building, int(st_b.building_serial), int(st_b.serial), st_b.dirty])

	if not posted_b:
		sem_b.post()
	_cleanup_mesh_jobs(dh, job_pool_ref)
	dh.free()


func _test_clear_sections_free_later_matrix() -> void:
	var FreeLater := preload("res://scripts/world/free_later.gd")
	var Switches := preload("res://scripts/switches.gd")
	var saved_fl_on := FreeLater.on
	var saved_args: PackedStringArray = Switches._cached_args.duplicate()
	var saved_has_cache: bool = Switches._has_cache
	FreeLater.on = true
	var combos: Array = [
		[false, false, false],
		[false, true, false],
		[true, false, false],
		[true, true, true],
	]
	for combo: Array in combos:
		var pwc: bool = bool(combo[0])
		var ss: bool = bool(combo[1])
		var expect_fl: bool = bool(combo[2])
		Switches.set_test_args(PackedStringArray(["--pipe-warm-complete=on" if pwc else "--pipe-warm-complete=off"]))
		var dh := _new_dh()
		dh.spike_slice = ss
		root.add_child(dh)
		var st := DistantHorizon.SectionState.new()
		st.key = Vector3i(0, 0, 0)
		var mi := MeshInstance3D.new()
		dh.add_child(mi)
		st.node = mi
		dh._sections[st.key] = st
		var ret_mi := MeshInstance3D.new()
		dh.add_child(ret_mi)
		dh._retiring.append({"node": ret_mi, "rect": Rect2i(0, 0, 4, 4), "level": 0, "chunk_mask": 0, "key": st.key})
		var wait_before := FreeLater.waiting()
		dh._clear_sections(false)
		var added := FreeLater.waiting() - wait_before
		var used_fl := added == 2
		check(used_fl == expect_fl and (added == 0 or added == 2),
			"_clear_sections FreeLater matrix (pwc=%s spike_slice=%s): expect_fl=%s added=%d" % [pwc, ss, expect_fl, added])
		# Drain FreeLater nodes added by this combo so subsequent checks start clean.
		while FreeLater.waiting() > wait_before:
			FreeLater.step()
		dh.free()
	Switches._cached_args = saved_args
	Switches._has_cache = saved_has_cache
	Switches._args_gen += 1
	FreeLater.on = saved_fl_on



## A far view past its handshake whose chart holds chunks 8..11 of row 0 only, with one near section over chunks 0..3.
func _new_bridged() -> BridgedHorizon:
	var dh := BridgedHorizon.new()
	dh.fake = FakeBridge.new()
	dh.enabled = true
	dh._handshake_sent = true
	dh._charted_known = true
	dh._charted_rows = {0: PackedInt32Array([8, 12])}
	for sx: int in [0, 2]:
		var st := DistantHorizon.SectionState.new()
		st.key = Vector3i(0, sx, 0)
		st.sx = sx
		st.sec_chunks = int(DistantHorizon.SECTION_CHUNKS[0])
		st.cell_tiles = 4.0
		dh._sections[st.key] = st
	_free_nodes.append(dh)
	_free_nodes.append(dh.fake)
	return dh


func _hold(dh: BridgedHorizon, c: Vector2i) -> void:
	var ch := FakeChunk.new()
	ch.cx = c.x
	ch.cy = c.y
	dh._mem_chunks[c] = ch


## The chunks the far view asks for in `n` of its steps, each answered at once with fresh data (or `none`).
func _asked(dh: BridgedHorizon, n: int, none := false) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for i in n:
		dh._drain_pending_invalidations()
		dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
		for cmd: Dictionary in dh.fake.take("want"):
			var res := int(cmd["res"])
			@warning_ignore("integer_division")
			var cells := (32 / res) * (32 / res)
			for at: Array in cmd["c"]:
				out.append(Vector2i(at[0], at[1]))
				var msg := {"t": "lod", "cx": at[0], "cy": at[1], "res": res}
				msg.merge({"none": true} if none else {"rv": 5, "tl": [1, cells], "el": [0, 0, cells]})
				dh.handle(msg)
	return out


## What was charted since the last chart (asked for every 180 s) is held from the near view and not on our copy of it.
func _test_held_off_chart() -> void:
	var held := Vector2i(1, 0)
	var dh := _new_bridged()
	_hold(dh, held)
	_hold(dh, Vector2i(9, 0))
	dh._known_region_revs[Vector2i.ZERO] = 1
	for x in [8, 10, 11]:
		_hold(dh, Vector2i(x, 0))
	_asked(dh, 4)
	dh.handle({"t": "lodr", "l": [0, 0, 2]})
	var got := _asked(dh, 6)
	check(got.has(Vector2i(9, 0)), "a held chunk on the chart is asked for again (%s)" % [got])
	check(got.count(held) == 1, "a held chunk our chart lacks is asked for again, once (%s)" % [got])
	check(dh.is_charted(held), "the server's answer puts it on the chart")
	check(not dh._stale_chunks.has(held), "it is fresh then")

	# Streamed ground is no leave to call it charted (remote_fog.gd): only the server's answer is.
	var dark := _new_bridged()
	_hold(dark, held)
	dark._known_region_revs[Vector2i.ZERO] = 1
	dark.handle({"t": "lodr", "l": [0, 0, 2]})
	got = _asked(dark, 6, true)
	check(got.count(held) == 1, "one the server says none to is asked for once (%s)" % [got])
	check(not dark.is_charted(held), "and stays off the chart")

	# Near ones are drawn from the world itself.
	var near := _new_bridged()
	_hold(near, held)
	near._loaded_chunks[held] = true
	near._known_region_revs[Vector2i.ZERO] = 1
	near.handle({"t": "lodr", "l": [0, 0, 2]})
	check(not _asked(near, 6).has(held), "a loaded chunk is not asked for")


## A region first walked into since the last chart: the server's list of counts did not have it.
func _test_first_region_count() -> void:
	var dh := _new_bridged()
	dh._known_region_revs[Vector2i(3, 3)] = 7
	dh._cached_region_revs[Vector2i(1, 0)] = 4
	for c: Vector2i in [Vector2i(1, 0), Vector2i(17, 0)]:
		var job: Variant = DistantHorizon.BakeJob.new()
		job.cx = c.x
		job.cy = c.y
		job.gen = dh._surface_gen
		job.result = FakeChunk.new()
		job.result.cx = c.x
		job.result.cy = c.y
		var tid: int = JobPool.task(func() -> void: pass, JobPool.FAR, "test", job, "dh")
		dh._bake_jobs.append([tid, job])
	var until := Time.get_ticks_msec() + 5000
	while not dh._bake_jobs.is_empty() and Time.get_ticks_msec() < until:
		dh._poll_bake_jobs()
	check(dh._bake_jobs.is_empty() and dh._mem_chunks.size() == 2, "the chunks baked from the near view are held")
	dh._revs_timer = DistantHorizon.REVS_REFRESH_INTERVAL
	dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
	var asked: Array = dh.fake.take("revs")
	var regions: Array = asked[0]["rg"] if asked.size() == 1 else []
	check(regions.has([0, 0, 0]), "the question names a held chunk's region without a count (%s)" % [regions])
	check(regions.has([3, 3, 7]), "and those with one")
	check(not regions.has([1, 0, 0]), "a region the disk cache has a count for keeps that one (%s)" % [regions])
	dh.handle({"t": "lodr", "l": [0, 0, 900]})
	check(_asked(dh, 6).has(Vector2i(1, 0)), "its first count asks for the held chunk again")


## New ground in reach while a batch that only makes chunks finer is under way: asked for at once, not after the last of it.
func _test_missing_first() -> void:
	for on: bool in [true, false]:
		var dh := _new_bridged()
		dh.narrow_inval = on
		for x in range(8, 12):
			_hold(dh, Vector2i(x, 0))
			dh._mem_chunks[Vector2i(x, 0)].res = 16
		dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
		var fine: Array = dh.fake.take("want")
		check(fine.size() == 1 and int(fine[0]["res"]) == 4 and (fine[0]["c"] as Array).size() == 4, "four chunks to be made finer (%s)" % [fine])
		dh._charted_rows = {0: PackedInt32Array([1, 3, 8, 12])}  # two more explored, nothing known of them
		dh._charted_sec_cache.clear()
		for k: Vector3i in dh._sections:
			dh._sections[k].needs_missing_scan = true
			dh._sections[k].complete = false
		dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
		check(dh.fake.take("want").is_empty(), "not in the same moment")
		dh._last_want_msec -= DistantHorizon.MISSING_FIRST_MSEC
		dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
		var got: Array = dh.fake.take("want")
		if not on:
			check(got.is_empty(), "--dh-narrow-inval=off: they wait for the finer ones, as before (%s)" % [got])
			continue
		check(got.size() == 1 and int(got[0]["res"]) == 16 and got[0]["c"] == [[1, 0], [2, 0]], "the two are asked for, coarse (%s)" % [got])
		check(dh._in_flight.size() == 2, "and only they are waited for (%s)" % [dh._in_flight.keys()])
		dh._last_want_msec -= DistantHorizon.MISSING_FIRST_MSEC
		dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
		check(dh.fake.take("want").is_empty(), "they are not put off again themselves")
		for x in [1, 2]:
			dh.handle({"t": "lod", "cx": x, "cy": 0, "res": 16, "rv": 5, "tl": [1, 4], "el": [0, 0, 4]})
		var after := _asked(dh, 8)
		for x in [1, 2, 8, 9, 10, 11]:
			check(after.count(Vector2i(x, 0)) == 1, "then all are made finer, each asked for once (%s)" % [after])


## One round of the far view: its question about regions, then everything it asks for until the next, answered at once.
func _round(dh: BridgedHorizon) -> Array:
	dh._revs_timer = DistantHorizon.REVS_REFRESH_INTERVAL
	dh.fake.sent.clear()
	dh._drive_lod_sub(Vector3.ZERO, [] as Array[Plane])
	var asked: Array = dh.fake.sent.filter(func(cmd: Dictionary) -> bool: return cmd["act"] == "revs")
	return [asked[0]["rg"] if asked.size() == 1 else [], _asked(dh, 12)]


## Far ground from the server in regions nothing was counted for (a save explored without the mod): the first change there.
func _test_first_counts_far() -> void:
	var dh := _new_bridged()
	dh._sections.clear()
	dh._known_region_revs[Vector2i(-9, 0)] = 3
	var far: Array[Vector2i] = [Vector2i(5, 1), Vector2i(1, 1), Vector2i(3, 1)]
	for r in far:
		var level := DistantHorizon.SECTION_CHUNKS.find(16)
		var st := DistantHorizon.SectionState.new()
		st.key = Vector3i(level, r.x, r.y)
		st.level = level
		st.sx = r.x
		st.sy = r.y
		st.sec_chunks = 16
		st.cell_tiles = 32.0
		dh._sections[st.key] = st
		for i in 200:
			@warning_ignore("integer_division")
			var c := Vector2i(r.x * 16 + i % 16, r.y * 16 + i / 16)
			var had: int = dh._mem_chunks.size()
			dh.handle({"t": "lod", "cx": c.x, "cy": c.y, "res": 32, "rv": 1, "tl": [1, 1], "el": [0, 0, 1]})
			check(dh._mem_chunks.size() == had + 1, "a chunk from the server is held")
	# The server's first list may come after its first chunks: a count in it is no change.
	dh.handle({"t": "lodr", "l": [5, 1, 2]})
	check(dh._first_counts.is_empty() and dh._stale_chunks.is_empty(), "a count in the server's first list is not a change")
	dh._known_region_revs.erase(Vector2i(5, 1))
	dh._countless_regions[Vector2i(5, 1)] = false
	var got := _round(dh)
	for r in far:
		check((got[0] as Array).has([r.x, r.y, 0]), "the question names region %s without a count (%s)" % [r, got[0]])
	check((got[0] as Array).size() == 4 and (got[1] as Array).is_empty(), "each once, and nothing is asked for yet (%s)" % [got])
	# All three change at once: the nearest first, 256 chunks a round, each chunk once.
	dh.handle({"t": "lodr", "l": [5, 1, 1, 1, 1, 1, 3, 1, 1]})
	var seen := {}
	var firsts: Array[int] = []
	var sizes: Array[int] = []
	for i in 4:
		got = _round(dh)
		sizes.append((got[1] as Array).size())
		if not (got[1] as Array).is_empty():
			firsts.append((got[1][0] as Vector2i).x / 16)
		for c: Vector2i in got[1]:
			seen[c] = int(seen.get(c, 0)) + 1
		if i == 0:
			check((got[0] as Array).has([1, 1, 1]) and not (got[0] as Array).has([1, 1, 0]), "it goes by its count then (%s)" % [got[0]])
	check(seen.size() == 600 and seen.values().max() == 1, "each held chunk is asked for once (%d)" % seen.size())
	check(sizes.max() <= 256 and sizes[3] == 0, "at most 256 a round (%s)" % [sizes])
	check(firsts == ([1, 3, 5] as Array[int]), "the nearest region first (%s)" % [firsts])
	check(dh._first_counts.is_empty() and dh._stale_chunks.is_empty(), "and all of it is fresh")

	# On the chart the ordinary scan asks; ground drawn from the world is not asked for.
	var near := _new_bridged()
	for x in 4:
		near.handle({"t": "lod", "cx": x + 8, "cy": 0, "res": 2, "rv": 1, "tl": [1, 256], "el": [0, 0, 256]})
	near._loaded_chunks[Vector2i(9, 0)] = true
	_round(near)
	near.handle({"t": "lodr", "l": [0, 0, 1]})
	var again: Array = _round(near)[1]
	for x in [8, 10, 11]:
		check(again.count(Vector2i(x, 0)) == 1, "chunk %d on the chart is asked for again, once (%s)" % [x, again])
	check(not again.has(Vector2i(9, 0)) and near._stale_chunks.has(Vector2i(9, 0)), "a loaded one waits until it is needed")
	# A second change while it waits: read at once like any other.
	near._countless_regions[Vector2i(2, 2)] = true
	near.handle({"t": "lodr", "l": [2, 2, 1]})
	check(near._first_counts.has(Vector2i(2, 2)), "it waits its turn")
	near.handle({"t": "lodr", "l": [2, 2, 2]})
	check(not near._first_counts.has(Vector2i(2, 2)) and near._pending_invalidations.size() == 1, "changed again, it doesn't")

	# More regions than a question holds: all of them named in a few.
	var many := _new_bridged()
	for i in 700:
		many._known_region_revs[Vector2i(i, 90)] = 1
		many._countless_regions[Vector2i(i, 80)] = false
	for i in 6:
		var rg: Array = _round(many)[0]
		check(rg.size() == 512, "a question names 512 regions (%d)" % rg.size())
	check(not many._countless_regions.values().has(false), "all are named in time (%d not)" % many._countless_regions.values().count(false))


## Much ground charted since the last chart is asked for over several questions, and a map on the chart by name not at all.
func _test_off_chart_spread() -> void:
	var dh := _new_bridged()
	dh._sections.clear()  # (the ordinary scan asks for nothing here)
	var l: Array = []
	for rx in 3:
		dh._known_region_revs[Vector2i(rx, 1)] = 1
		l.append_array([rx, 1, 2])
	for i in 600:
		@warning_ignore("integer_division")
		_hold(dh, Vector2i(i % 48, 16 + i / 48))
	dh.handle({"t": "lodr", "l": l})
	var seen := {}
	var rounds: Array[int] = []
	for i in 4:
		var got := _asked(dh, 12)
		rounds.append(got.size())
		for c in got:
			seen[c] = int(seen.get(c, 0)) + 1
		dh._revs_timer = DistantHorizon.REVS_REFRESH_INTERVAL
	check(rounds == ([256, 256, 88, 0] as Array[int]), "600 chunks off the chart asked for over three questions (%s)" % [rounds])
	check(seen.size() == 600 and seen.values().max() == 1, "each of them once (%d)" % seen.size())

	var wide := _new_bridged()
	l.clear()
	for rx in 8:
		for ry in 8:
			wide._known_region_revs[Vector2i(rx, ry)] = 1
			l.append_array([rx, ry, 2])
	for cy in 128:
		wide._charted_rows[cy] = PackedInt32Array([0, 128])
		for cx in 128:
			_hold(wide, Vector2i(cx, cy))
	wide.handle({"t": "lodr", "l": l})
	while not wide._pending_invalidations.is_empty():
		wide._drain_pending_invalidations()
	check(wide._stale_chunks.size() == 16384 and wide._off_chart.is_empty(), "16384 charted chunks: none asked for by name (%d)" % wide._off_chart.size())


## Sixteen chunks of a section are asked for finer and come one by one (the bridge reads a coast's a few lines a tick):
## the section that has a picture is made again once, when they are all there, not for each of them.
func _test_settle() -> void:
	var was: bool = DistantHorizon.settle
	for on: bool in [true, false]:
		DistantHorizon.settle = on
		var dh := _new_bridged()
		dh.noted = true
		var key := Vector3i(0, 0, 0)
		var st: Object = dh._sections[key]
		st.dirty = false
		dh._sections[Vector3i(0, 2, 0)].dirty = false
		var made := func() -> int:
			dh.due.clear()
			dh._dispatch_sections([st])
			var n := dh.due.count(key)
			if n > 0:
				st.dirty = false
			return n
		var comes := func(x: int, y: int) -> void:
			dh.handle({"t": "lod", "cx": x, "cy": y, "res": 4, "rv": 5, "tl": [1, 64], "el": [0, 0, 64]})
		var held: Array[Vector2i] = []
		for i in 12:
			@warning_ignore("integer_division")
			held.append(Vector2i(i % 4, i / 4))
			_hold(dh, held[i])
		# Nothing drawn there yet: the first mesh doesn't wait.
		for c in held:
			dh._in_flight[c] = Time.get_ticks_msec()
		comes.call(0, 0)
		check(made.call() == 1, "settle %s: a section with no mesh is made at once" % on)
		st.node = _node()
		var n := 0
		for c in held.slice(1):
			comes.call(c.x, c.y)
			n += made.call()
		check(n == (1 if on else 11), "settle %s: made %d times for eleven finer chunks" % [on, n])
		check(not st.dirty and dh._in_flight.is_empty(), "settle %s: and nothing is left to make" % on)
		# A chunk that had no picture: at once, whatever else is on its way.
		for c in held:
			dh._in_flight[c] = Time.get_ticks_msec()
		comes.call(0, 0)
		comes.call(0, 3)
		check(made.call() == 1, "settle %s: bare ground is drawn at once" % on)
		# One that the near view gives up: at once too, the ground there waits for it.
		dh._handoff_urgent[Vector2i(1, 0)] = Time.get_ticks_msec()
		comes.call(2, 0)
		comes.call(1, 0)
		check(made.call() == 1, "settle %s: a chunk handed over is drawn at once" % on)
		dh._handoff_urgent.clear()
		# The rest never comes: it waits SETTLE_MSEC, not for ever.
		comes.call(3, 0)
		if on:
			check(made.call() == 0 and st.dirty, "the rest is waited for")
			st.settle_until -= DistantHorizon.SETTLE_MSEC
		check(made.call() == 1, "settle %s: but not longer than SETTLE_MSEC" % on)
	DistantHorizon.settle = was
