extends SceneTree
## ChunkBuildNative (client/native/belt_sim) against chunk_view.gd's GDScript ChunkPrepJob loops:
## pack_buffer and box_bounds on the same random inputs; prints the max difference and each one's time.
## collect_rows (--native-collect) against _walk_rec on random records: the same lists (order aside).
##   godot --headless --audio-driver Dummy --path client -s res://tests/chunk_build_native_test.gd
## Skips (exit 0) when the extension isn't loaded.

const ChunkView := preload("res://scripts/world/chunk_view.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const PipelineWarm := preload("res://scripts/world/pipeline_warm.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")


func _init() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists(&"ChunkBuildNative"):
		print("chunk_build_native_test: ChunkBuildNative not loaded, skipped")
		quit(0)
		return
	var nat: Object = ClassDB.instantiate(&"ChunkBuildNative")
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var fails := 0
	for n in [1, 40, 500, 5000]:
		var xf: Array = []
		var cols: Array = []
		for i in n:
			var b := Basis(Vector3.UP, rng.randf() * TAU) * Basis.from_scale(Vector3(rng.randf_range(0.5, 2.0), rng.randf_range(0.5, 2.0), rng.randf_range(0.5, 2.0)))
			xf.append(Transform3D(b, Vector3(rng.randf_range(-500, 500), rng.randf_range(0, 4), rng.randf_range(-500, 500))))
			cols.append(Color(rng.randf(), rng.randf(), rng.randf(), rng.randf()))
		var box := AABB(Vector3(-1.5, 0, -1.0), Vector3(3.0, 2.5, 2.0))
		for combo in [[false, false, false], [true, false, false], [false, true, false], [true, true, false], [false, false, true], [true, true, true]]:
			var c: Array = cols if combo[0] else []
			var with_c := bool(combo[0])
			var custom := bool(combo[1])
			var upright := bool(combo[2])
			var t0 := Time.get_ticks_usec()
			var r: PackedFloat32Array = nat.pack_buffer(xf, c, custom, upright)
			var t1 := Time.get_ticks_usec()
			var stride: int = 12 + (4 if with_c else 0) + (4 if custom else 0)
			var d := 0.0
			if r.size() != n * stride:
				d = INF
			else:
				for i in n:
					var t: Transform3D = xf[i]
					var o: int = i * stride
					if upright:
						d = maxf(d, absf(r[o + 0] - 1.0))
						d = maxf(d, absf(r[o + 3] - t.origin.x))
						d = maxf(d, absf(r[o + 5] - 1.0))
						d = maxf(d, absf(r[o + 7] - t.origin.y))
						d = maxf(d, absf(r[o + 10] - 1.0))
						d = maxf(d, absf(r[o + 11] - t.origin.z))
					else:
						var exp_t := [t.basis.x.x, t.basis.y.x, t.basis.z.x, t.origin.x,
							t.basis.x.y, t.basis.y.y, t.basis.z.y, t.origin.y,
							t.basis.x.z, t.basis.y.z, t.basis.z.z, t.origin.z]
						for k in 12:
							d = maxf(d, absf(r[o + k] - exp_t[k]))
					if with_c:
						var col: Color = cols[i]
						d = maxf(d, absf(r[o + 12] - col.r))
						d = maxf(d, absf(r[o + 13] - col.g))
						d = maxf(d, absf(r[o + 14] - col.b))
						d = maxf(d, absf(r[o + 15] - col.a))
			if d > 1e-5:
				fails += 1
			if combo == [true, true, false]:
				print("pack n=%d colors+custom: native %d us, max diff %s" % [n, t1 - t0, d])
			elif d > 1e-5:
				print("pack n=%d %s: max diff %s" % [n, combo, d])
		var t3 := Time.get_ticks_usec()
		var nb: AABB = nat.box_bounds(box, xf)
		var t4 := Time.get_ticks_usec()
		var gb := AABB()
		for i in n:
			var b: AABB = (xf[i] as Transform3D) * box
			gb = b if i == 0 else gb.merge(b)
		var bd := maxf(absf(gb.position.x - nb.position.x), maxf(absf(gb.position.y - nb.position.y), absf(gb.position.z - nb.position.z)))
		bd = maxf(bd, maxf(absf(gb.size.x - nb.size.x), maxf(absf(gb.size.y - nb.size.y), absf(gb.size.z - nb.size.z))))
		print("bounds n=%d: native %d us, max diff %s" % [n, t4 - t3, bd])
		if bd > 1e-4:
			fails += 1
	# the empty case
	if nat.pack_buffer([], [], false, false).size() != 0:
		fails += 1
	call_deferred("_collect_all", nat, rng, fails)  # (world.gd needs the autoloads: loaded once they are in)


func _collect_all(nat: Object, rng: RandomNumberGenerator, fails: int) -> void:
	if not nat.has_method(&"collect_rows"):
		print("collect_rows: not in this DLL, skipped")
	else:
		var world_script: GDScript = load("res://scripts/world/world.gd")
		for n in [0, 7, 600, 5000]:
			fails += _collect_parity(nat, rng, n, world_script, false)
		fails += _collect_parity(nat, rng, 5000, world_script, true)  # as a build for a change sees them
		if not nat.has_method(&"shape_key"):
			print("walk shapes: shape_key not in this DLL, skipped")
		else:
			fails += _shape_parity(nat, world_script)
			if not nat.has_method(&"tree_xform"):
				print("tree shapes: tree_xform not in this DLL, skipped")
			else:
				fails += _tree_parity(nat, world_script)
				fails += _ext_parity(nat, world_script)
			fails += _painted_turret_parity(world_script)
			if not ClassDB.class_exists(&"ChunkWalkNative"):
				print("walk job: ChunkWalkNative not in this DLL, skipped")
			else:
				fails += _walk_job_parity(world_script)
	print("chunk_build_native_test: %d fails" % fails)
	quit(1 if fails > 0 else 0)


## Random records, most of them as the record cache holds them, walked by _walk_records with collect_rows and
## with _walk_rec alone: both sides' lists must hold the same (instances paired with their records).
## `cached`: every record as the record cache holds it, no ghosts, cargo or covers (a build for a change).
func _collect_parity(nat: Object, rng: RandomNumberGenerator, n: int, world_script: GDScript, cached: bool) -> int:
	var protos := ProtoDB.new()
	var kinds := [["transport-belt", "transport-belt"], ["assembling-machine-1", "assembling-machine"], ["inserter", "inserter"],
		["tree-01", "tree"], ["loader", "loader"], ["pipe-to-ground", "pipe-to-ground"], ["electric-mining-drill", "mining-drill"],
		["train-stop", "train-stop"], ["dummy-thing", "simple-entity"], ["iron-ore", "resource"]]
	var rows: Array = []
	for i in kinds.size():
		rows.append([i + 1, kinds[i][0], kinds[i][1], -1, -1, 1, 1, 200, 100, 50, 2, 2])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	for i in 6:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		if i % 2 == 0:
			am.set_meta(ModelLods.ARRAYS_META, [])  # bakeable: what a far merge may draw
		meshes.append(am)
	var part_lists: Array = [[], [], [1, 2]]
	var cv: ChunkView = ChunkView.new()
	var seen := {}
	for i in 5:
		seen[meshes[i]] = true  # meshes[5] not yet known warm: GDScript's model_ready
	var working := {}
	var gen := ModelLibrary.generation
	for i in n:
		var r = world_script.Rec.new()
		r.unit = i + 1
		r.key = r.unit if rng.randf() < 0.8 else "x:%d" % i
		r.proto_id = rng.randi_range(0, kinds.size() + 1)  # 0 and the last: no prototype
		if cached:
			r.proto_id = [1, 2, 3, 4, 5][rng.randi_range(0, 4)]
		r.pos = Vector2(rng.randi_range(-40, 40) + 0.5, rng.randi_range(-40, 40) + 0.5)
		r.dir = rng.randi_range(0, 3) * 4
		var extra := {}
		for k in ["gh", "hid", "r", "g", "cb", "fa", "pc"]:
			if rng.randf() < (0.0 if cached else 0.06):
				extra[k] = rng.randi_range(0, 15)
		r.extra = extra
		r.covers = 1 if rng.randf() < 0.03 and not cached else 0
		r.cache_gen = gen if rng.randf() < 0.9 or cached else gen - 1
		r.cache_mesh = meshes[rng.randi_range(0, 4 if cached else 5)] if rng.randf() < 0.97 or cached else null
		r.cache_parts = part_lists[rng.randi_range(0, 2)]
		r.cache_xform = Transform3D(Basis(Vector3.UP, rng.randi_range(0, 3) * PI / 2), Vector3(r.pos.x, 0.0, r.pos.y))
		r.cache_is_belt = rng.randf() < 0.4
		r.cache_belt_kind = "k%d" % rng.randi_range(0, 2)
		r.cache_rings = [[r.pos.x, r.pos.y, 0.5, 0.5]] if rng.randf() < 0.9 else []
		r.cache_row = [r.cache_mesh, r.cache_parts, r.cache_xform, r.cache_is_belt, r.cache_belt_kind, r.cache_rings]
		if rng.randf() < 0.3:
			working[r.unit] = 5 if rng.randf() < 0.5 else 1
		cv.entities[r.key] = r
	var made: Array = []
	var times: Array = []
	var ext_was := ChunkView.native_walk_ext
	ChunkView.native_walk_ext = false  # (the records here hold made-up caches, covers and open ends: _ext_parity has real ones)
	for native in [false, true]:
		PipelineWarm._seen_mesh = seen.duplicate()
		var lists := ChunkView.DrawLists.new()
		var t0 := Time.get_ticks_usec()
		if native:
			cv._walk_records(lists, protos, working, false, true, cv.build_serial)
		else:
			_gd_walk_records(cv, lists, protos, working)
		times.append(Time.get_ticks_usec() - t0)
		made.append(_lists_rows(lists))
	ChunkView.native_walk_ext = ext_was
	cv.free()
	var bad := 0
	for k in made[0]:
		if made[0][k] != made[1].get(k):
			bad += 1
			print("collect_rows n=%d: %s differs\n  gd     %s\n  native %s" % [n, k, str(made[0][k]).left(400), str(made[1].get(k)).left(400)])
	print("collect_rows n=%d%s: gd %d us, native %d us, %d parts differ" % [n, " cached" if cached else "", times[0], times[1], bad])
	return bad


static func _gd_walk_records(cv: ChunkView, lists: ChunkView.DrawLists, protos: ProtoDB, working: Dictionary) -> void:
	var scattered := {}
	for rec in cv.entities.values():
		cv._walk_rec(rec, lists, protos, working, false, true, scattered)
	ChunkView._finish_scattered(lists, scattered)


## A DrawLists' contents as sorted strings per part (order aside, each instance with its record).
func _lists_rows(l: ChunkView.DrawLists) -> Dictionary:
	var out := {}
	for side in [["keep", l.keep], ["merge", l.merge]]:
		var p: ChunkView.DrawPart = side[1]
		var tag: String = side[0]
		var inst: Array = []
		for m in p.by_model:
			var xs: Array = p.by_model[m]
			var rs: Array = p.recs_by_model[m]
			if xs.size() != rs.size():
				inst.append("size mismatch %d" % m.get_instance_id())
			for i in xs.size():
				inst.append("%d %s %s %s" % [m.get_instance_id(), xs[i], rs[i][0].key, rs[i][1]])
			inst.append("parts %d %s" % [m.get_instance_id(), p.parts_by_model[m]])
		inst.sort()
		out[tag + ".inst"] = inst
		var rings: Array = []
		for g in p.rings:
			rings.append(str(g))
		rings.sort()
		out[tag + ".rings"] = rings
		var sw: Array = p.switchable.keys().map(func(k): return str(k))
		sw.sort()
		out[tag + ".switchable"] = sw
		var bk: Array = []
		for m in p.belt_kinds:
			bk.append("%d %s" % [m.get_instance_id(), p.belt_kinds[m]])
		bk.sort()
		out[tag + ".belt_kinds"] = bk
		out[tag + ".belt_box"] = [p.belt_lo, p.belt_hi] if not p.belt_kinds.is_empty() else []
		out[tag + ".waiting"] = p.waiting
	var wo: Array = []
	for u in l.w_off:
		wo.append("%s %s" % [u, l.w_off[u]])
	wo.sort()
	out["w_off"] = wo
	var far: Array = []
	for m in l.far_xf:
		for x in l.far_xf[m]:
			far.append("%d %s %s %s" % [m.get_instance_id(), l.far_type[m], l.far_parts[m], x])
	for r in l.far_slow:
		far.append("slow %s" % r.key)
	far.sort()
	out["far"] = far
	out["waiting"] = l.waiting
	return out


## --walk-shape: a chunk's first build (every record new) with the shape templates a first chunk left, against
## _walk_rec alone on the same records: the same models, transforms exact, the same records, parts, switchable,
## belt kinds and bounds, far lists and record caches; contact rings within 1e-5, and ContactShade.joined the
## same on a belt line. Then a generation bump empties the table. Prints the first walk's us a record.
func _shape_parity(nat: Object, world_script: GDScript) -> int:
	var protos := ProtoDB.new()
	var kinds := [["transport-belt", "transport-belt", 1], ["underground-belt", "underground-belt", 1], ["pipe", "pipe", 1],
		["pipe-to-ground", "pipe-to-ground", 1], ["stone-wall", "wall", 1], ["rail-signal", "rail-signal", 1],
		["assembling-machine-1", "assembling-machine", 3], ["inserter", "inserter", 1], ["tree-01", "tree", 1],
		["train-stop", "train-stop", 2], ["electric-mining-drill", "mining-drill", 3], ["wooden-chest", "container", 1],
		["gate", "gate", 1]]
	var rows: Array = []
	for i in kinds.size():
		var h: float = float(kinds[i][2]) * 0.5
		rows.append([i + 1, kinds[i][0], kinds[i][1], -h, -h, h, h, 200, 100, 50, kinds[i][2], kinds[i][2]])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	for i in (kinds.size() + 1) * 3:  # three a prototype (its models and variants): a model is one type's
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		if i % 2 == 0:
			am.set_meta(ModelLods.ARRAYS_META, [])
		if i % 5 == 1 or i % 5 == 4:
			am.set_meta(ContactShade.META, [[Rect2(-0.4, -0.45, 0.8, 0.9), 0.1], [Rect2(0.15, -0.5, 0.3, 0.2), 0.05]])
		if i % 5 == 2:
			am.set_meta(ContactShade.MASK_META, [Rect2(-1.2, -0.9, 2.4, 1.8), 3, -1])
		meshes.append(am)
	var part_lists: Array = [[], [], [1, 2]]
	var seen := {}
	for i in meshes.size():
		if i % 7 != 5:
			seen[meshes[i]] = true  # the others not yet known warm
	# Variants of one model (as a pack with assembling-machine-1-1.glb...): the seed picks one of three.
	if ModelLibrary._variants_version != ModelLibrary.ModelPacks.version:
		ModelLibrary._variants.clear()
		ModelLibrary._variants_version = ModelLibrary.ModelPacks.version
	ModelLibrary._variants["assembling-machine-1"] = ["assembling-machine-1@p", "assembling-machine-1-1@p", "assembling-machine-1-2@p"]
	ModelLibrary._variants["inserter"] = ["inserter@p", "inserter-1@p"]
	var gen := ModelLibrary.generation
	var warm: Array = _shape_recs(world_script, 11, 4000, 0)
	var line: Array = []
	for i in 24:  # a straight belt line east (ContactShade.joined)
		line.append(_shape_rec(world_script, 900000 + i, Vector2(-12.5 + i, 30.5), 1, 4, {}))
	var cold: Array = []
	for copy in 3:
		var recs: Array = _shape_recs(world_script, 23, 5000, 100000)
		for i in 24:
			recs.append(_shape_rec(world_script, 900000 + i, Vector2(-12.5 + i, 30.5), 1, 4, {}))
		cold.append(recs)
	# Every record's model ready (resolve_entity's memo): a mesh and parts per entity_models() names.
	if ModelLibrary._resolved_gen != ModelLibrary.generation:
		ModelLibrary._resolved.clear()
		ModelLibrary._resolved_gen = ModelLibrary.generation
	for list: Array in [warm, line] + cold:
		for r in list:
			var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
			var names := ModelLibrary.entity_models(proto.name, proto.type, r.extra, r.dir)
			var mkey: String = names[0] if names.size() == 1 else "|".join(names)
			if not ModelLibrary._resolved.has(mkey):
				var hh := absi(hash(mkey))
				var mi: int = int(r.proto_id) * 3 + hh % 3  # (a model's parts are its own: one list a mesh)
				ModelLibrary._resolved[mkey] = [true, meshes[mi], part_lists[mi % part_lists.size()]]
	var probing_was: bool = Probing.on
	Probing.on = true
	var shape_was: bool = ChunkView.walk_shape
	var made: Array = []
	var times: Array = []
	var hits := 0
	# [native, shapes]: _walk_rec alone, collect_rows without shapes, collect_rows with them (after a warm chunk).
	var runs := [[false, false], [true, false], [true, true]]
	for k in runs.size():
		ChunkView.walk_shape = runs[k][1]
		ChunkView._shape_nat_tried = false
		ChunkView._shape_nat = null
		ChunkView._shapes.clear()
		ChunkView._shape_counts.clear()
		PipelineWarm._seen_mesh = seen.duplicate()
		if runs[k][1]:
			var wv: ChunkView = ChunkView.new()
			for r in warm + line.duplicate():
				wv.entities[r.key] = r
			wv._walk_records(ChunkView.DrawLists.new(), protos, {}, false, true, wv.build_serial)
			wv.free()
			print("walk shapes: %d templates from the warm chunk" % ChunkView._shapes.size())
		var cv: ChunkView = ChunkView.new()
		for r in cold[k]:
			cv.entities[r.key] = r
		var lists := ChunkView.DrawLists.new()
		ChunkView.counters.erase("walk_shape_hits")
		var t0 := Time.get_ticks_usec()
		if runs[k][0]:
			cv._walk_records(lists, protos, {}, false, true, cv.build_serial)
		else:
			_gd_walk_records(cv, lists, protos, {})
		times.append(Time.get_ticks_usec() - t0)
		if runs[k][1]:
			hits = int(ChunkView.counters.get("walk_shape_hits", 0))
		made.append(lists)
		cv.free()
	var bad := 0
	bad += _shape_compare(made[0], made[2], cold[0], cold[2], "shapes")
	bad += _shape_compare(made[0], made[1], cold[0], cold[1], "no shapes")
	var n: int = cold[0].size()
	print("walk shapes: first walk of %d records: gd %.2f us/rec, native no shapes %.2f us/rec, native shapes %.2f us/rec, %d hits, %d parts differ" % [
		n, float(times[0]) / n, float(times[1]) / n, float(times[2]) / n, hits, bad])
	if hits < n / 5:
		print("walk shapes: too few hits (%d)" % hits)
		bad += 1
	# A first walk whose shapes are all known (the warm chunk's records again, new): each record's cost both ways.
	var again: Array = []
	for copy in 2:
		var recs2: Array = _shape_recs(world_script, 11, 4000, 200000).filter(func(r): return _hittable(r))
		for r in recs2:
			var proto2: ProtoDB.EntityProto = protos.entity(r.proto_id)
			var names2 := ModelLibrary.entity_models(proto2.name, proto2.type, r.extra, r.dir)
			var mkey2: String = names2[0] if names2.size() == 1 else "|".join(names2)
			if not ModelLibrary._resolved.has(mkey2):
				var h2 := absi(hash(mkey2))
				var mi2: int = int(r.proto_id) * 3 + h2 % 3
				ModelLibrary._resolved[mkey2] = [true, meshes[mi2], part_lists[mi2 % part_lists.size()]]
		again.append(recs2)
	var t_again: Array = []
	for k in 2:
		ChunkView.walk_shape = k == 1
		ChunkView._shape_nat_tried = false
		ChunkView._shape_nat = null
		PipelineWarm._seen_mesh = seen.duplicate()
		for m in meshes:
			PipelineWarm._seen_mesh[m] = true  # (no pipelines compiled in the timing)
		var av: ChunkView = ChunkView.new()
		for r in again[k]:
			av.entities[r.key] = r
		ChunkView.counters.erase("walk_shape_hits")
		var t1 := Time.get_ticks_usec()
		av._walk_records(ChunkView.DrawLists.new(), protos, {}, false, true, av.build_serial)
		t_again.append(Time.get_ticks_usec() - t1)
		if k == 1:
			hits = int(ChunkView.counters.get("walk_shape_hits", 0))
		av.free()
	var n2: int = again[0].size()
	print("walk shapes: first walk of %d records with their shapes known: shapes off %.2f us/rec, on %.2f us/rec (%d hits)" % [
		n2, float(t_again[0]) / n2, float(t_again[1]) / n2, hits])
	# A record with belt ends (or covers) whose shape is known still goes to _walk_rec, its cache untouched.
	var probe_recs: Array = _shape_recs(world_script, 11, 400, 300000).filter(func(r): return _hittable(r))
	var dl := ChunkView.DrawLists.new()
	var kp: Array = [dl.keep.by_model, dl.keep.recs_by_model, dl.keep.parts_by_model, dl.keep.switchable, dl.keep.belt_kinds, dl.keep.rings, dl.keep.belt_lo, dl.keep.belt_hi]
	var mp: Array = [dl.merge.by_model, dl.merge.recs_by_model, dl.merge.parts_by_model, dl.merge.switchable, dl.merge.belt_kinds, dl.merge.rings, dl.merge.belt_lo, dl.merge.belt_hi]
	var fp: Array = [dl.w_off, dl.far_xf, dl.far_type, dl.far_parts, dl.far_slow]
	var all_seen := {}
	for m in meshes:
		all_seen[m] = true
	var pctx: Array = [ModelLibrary.generation, {}, all_seen, {}, ChunkView._proto_row.bind(protos), Callable(ChunkView.FarChunks, &"merges"), ChunkView._shapes, ChunkView._shape_counts, 0]
	var plain: PackedInt32Array = nat.collect_rows(probe_recs, 0, probe_recs.size(), pctx, kp, mp, fp)
	var taken := probe_recs.size() - plain.size()
	for r in probe_recs:
		r.cache_gen = -1
		r.belt_ends = 1
	var ends: PackedInt32Array = nat.collect_rows(probe_recs, 0, probe_recs.size(), pctx, kp, mp, fp)
	var touched := probe_recs.filter(func(r): return r.cache_gen != -1).size()
	print("walk shapes: belt ends: %d of %d taken plainly, %d of them with belt ends (%d caches written)" % [taken, probe_recs.size(), probe_recs.size() - ends.size(), touched])
	if taken == 0 or ends.size() != probe_recs.size() or touched != 0:
		bad += 1
	# The table emptied when the models change.
	ChunkView._shape_tables(protos)
	var before := ChunkView._shapes.size()
	ModelLibrary.generation += 1
	ChunkView._shape_tables(protos)
	if before == 0 or not ChunkView._shapes.is_empty() or not ChunkView._shape_counts.is_empty():
		print("walk shapes: a generation bump left %d templates (had %d)" % [ChunkView._shapes.size(), before])
		bad += 1
	ModelLibrary.generation = gen
	# A pipe as the bridge sends it (`pc` with world.gd's `pc_mod`) keeps the shape path (perf-w4-fix S1).
	var pipe_rec = _shape_rec(world_script, 950001, Vector2(3.5, 3.5), 3, 0, {"pc": 5, "pc_mod": true})
	if int(nat.shape_base(pipe_rec)) < 0:
		print("walk shapes: a pipe with pc_mod has no shape key")
		bad += 1
	# The table emptied when the prototypes are cleared and added again (one ProtoDB, a new welcome: the same
	# instance, shifted ids) and when the models' layout changes (perf-w4-fix M1).
	ChunkView._shape_tables(protos)
	ChunkView._shapes[-12345] = []
	ChunkView._shape_counts[-12345] = 1
	protos.clear()
	var shifted: Array = []
	for row in rows:
		var row2: Array = row.duplicate()
		row2[0] = int(row[0]) + 7
		shifted.append(row2)
	protos.add_entities(shifted)
	ChunkView._shape_tables(protos)
	if not ChunkView._shapes.is_empty() or not ChunkView._shape_counts.is_empty():
		print("walk shapes: protos.clear() + re-add left %d templates" % ChunkView._shapes.size())
		bad += 1
	ChunkView._shapes[-12345] = []
	var layout_was := ModelLibrary.layout_generation
	ModelLibrary.layout_generation += 1
	ChunkView._shape_tables(protos)
	if not ChunkView._shapes.is_empty():
		print("walk shapes: a layout_generation bump left %d templates" % ChunkView._shapes.size())
		bad += 1
	ModelLibrary.layout_generation = layout_was
	# (The test's meshes out of the static tables before quit.)
	ModelLibrary._resolved.clear()
	ModelLibrary._variants.clear()
	PipelineWarm._seen_mesh = {}
	ChunkView._shapes.clear()
	ChunkView._shape_counts.clear()
	ChunkView.walk_shape = shape_was
	Probing.on = probing_was
	return bad


## Random records of every kind the shape table sees (and some it must leave to _walk_rec).
func _shape_recs(world_script: GDScript, seed: int, n: int, unit0: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var out: Array = []
	for i in n:
		var pid := rng.randi_range(1, 13)
		var extra := {}
		match pid:
			1:
				var s: Variant = [null, "s", "l", "r"][rng.randi_range(0, 3)]
				if s != null:
					extra["s"] = s
			2:
				extra["u"] = "i" if rng.randf() < 0.5 else "o"
			3:
				extra["pc"] = rng.randi_range(0, 15)
				extra["pc_mod"] = true  # (as world.gd sets it on every bridge record with `pc`)
				if rng.randf() < 0.3:
					extra["pw"] = 1
			4:
				extra["pc"] = rng.randi_range(0, 15)
				extra["pc_mod"] = true
			5, 13:
				extra["wc"] = rng.randi_range(0, 31)
				if rng.randf() < 0.3:
					extra["wg"] = rng.randi_range(0, 15)
			6:
				if rng.randf() < 0.5:
					extra["el"] = 1
				extra["sg"] = rng.randi_range(1, 4)
			7:
				if rng.randf() < 0.3:
					extra["fa"] = 1
				if rng.randf() < 0.2:
					extra["q"] = "rare"
			8:
				if rng.randf() < 0.3:
					extra["r"] = [1, 2]
				if rng.randf() < 0.2:
					extra["ai"] = ["item", "iron-plate"]
			10:
				if rng.randf() < 0.5:
					extra["col"] = [200, 30, 30]
			11:
				if rng.randf() < 0.2:
					extra["fa"] = 1
		if rng.randf() < 0.5:
			extra[ModelLibrary.VARIANT_KEY] = hash([i, seed, "variant"])
		if rng.randf() < 0.03:
			extra["zz"] = 1  # unknown: _walk_rec
		if rng.randf() < 0.02:
			extra[ModelLibrary.PACK_KEY] = "p"
		if rng.randf() < 0.02:
			extra["hid"] = 1
		if rng.randf() < 0.01:
			extra["cb"] = 3
		var pos := Vector2(rng.randi_range(-40, 40) + 0.5, rng.randi_range(-40, 40) + 0.5)
		var dir := rng.randi_range(0, 15) if pid == 6 else rng.randi_range(0, 3) * 4  # (signals: 16 ways)
		var r = _shape_rec(world_script, unit0 + i + 1, pos, pid, dir, extra)
		if rng.randf() < 0.03:
			r.covers = 1
		out.append(r)
	return out


## --tree-shape (night-perf iteration 4): trees' first walk from tree templates against _walk_rec alone on the same
## records: the same instance lists, record caches and far lists, transforms exact (NatureLooks' variations with
## fallen trees, a tree without looks, model variants); then tree_xform against _model_transform on 20,000 spots.
func _tree_parity(nat: Object, world_script: GDScript) -> int:
	var protos := ProtoDB.new()
	var kinds := [["tree-01", "tree"], ["tree-05", "tree"], ["zz-mod-tree", "tree"], ["inserter", "inserter"]]
	var rows: Array = []
	for i in kinds.size():
		rows.append([i + 1, kinds[i][0], kinds[i][1], -0.5, -0.5, 0.5, 0.5, 200, 100, 50, 1, 1])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	for i in 12:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		if i % 2 == 0:
			am.set_meta(ModelLods.ARRAYS_META, [])  # bakeable: merged far
		meshes.append(am)
	var seen := {}
	for m in meshes:
		seen[m] = true
	if ModelLibrary._variants_version != ModelLibrary.ModelPacks.version:
		ModelLibrary._variants.clear()
		ModelLibrary._variants_version = ModelLibrary.ModelPacks.version
	ModelLibrary._variants["tree-01"] = ["tree-01@p", "tree-01-1@p", "tree-01-2@p"]
	var mk := func(seed: int, n: int, unit0: int) -> Array:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed
		var out: Array = []
		for i in n:
			var pid := rng.randi_range(1, 4)
			var extra := {}
			if rng.randf() < 0.5:
				extra[ModelLibrary.VARIANT_KEY] = hash([i, seed, "tree"])
			if rng.randf() < 0.1:
				extra["d"] = 1  # marked for deconstruction: no model change
			if rng.randf() < 0.02:
				extra["zz"] = 1  # unknown: _walk_rec
			var pos := Vector2(rng.randf_range(-60.0, 60.0), rng.randf_range(-60.0, 60.0))
			var r = _shape_rec(world_script, unit0 + i + 1, pos, pid, 0, extra)
			r.fixed = Vector2i(rng.randi_range(-15000, 15000), rng.randi_range(-15000, 15000))
			r.pos = Vector2(r.fixed) / 256.0
			out.append(r)
		return out
	var warm: Array = []
	var cold: Array = []
	for copy in 2:
		warm.append(mk.call(3, 3000, 0))  # (a copy each run: a walk fills its records' caches)
		cold.append(mk.call(5, 6000, 100000))
	if ModelLibrary._resolved_gen != ModelLibrary.generation:
		ModelLibrary._resolved.clear()
		ModelLibrary._resolved_gen = ModelLibrary.generation
	for list: Array in warm + cold:
		for r in list:
			var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
			var names := ModelLibrary.entity_models(proto.name, proto.type, r.extra, r.dir)
			var mkey: String = names[0] if names.size() == 1 else "|".join(names)
			if not ModelLibrary._resolved.has(mkey):
				var mi: int = (int(r.proto_id) * 3 + absi(hash(mkey)) % 3) % meshes.size()
				ModelLibrary._resolved[mkey] = [true, meshes[mi], [] if mi % 2 == 0 else [1]]
	var probing_was: bool = Probing.on
	Probing.on = true  # (the hits are counted with the probe on)
	var shape_was: bool = ChunkView.walk_shape
	var tree_was: bool = ChunkView.tree_shape
	var yaws: PackedFloat32Array = ChunkView.yaw_table(true)
	if yaws.size() != 65536 * 4:
		print("tree shapes: yaw table %d values" % yaws.size())
		return 1
	var made: Array = []
	var times: Array = []
	var hits := 0
	var bad := 0
	for k in 2:
		ChunkView.walk_shape = true
		ChunkView.tree_shape = k == 1
		ChunkView._shape_nat_tried = false
		ChunkView._shape_nat = null
		ChunkView._shapes.clear()
		ChunkView._shape_counts.clear()
		ChunkView._tree_shapes.clear()
		PipelineWarm._seen_mesh = seen.duplicate()
		var wv: ChunkView = ChunkView.new()
		for r in warm[k]:
			wv.entities[r.key] = r
		wv._walk_records(ChunkView.DrawLists.new(), protos, {}, false, true, wv.build_serial)
		wv.free()
		if k == 1 and ChunkView._tree_shapes.is_empty():
			print("tree shapes: no templates from the warm chunk")
			bad += 1
		var cv: ChunkView = ChunkView.new()
		for r in cold[k]:
			cv.entities[r.key] = r
		var lists := ChunkView.DrawLists.new()
		ChunkView.counters.erase("walk_shape_hits")
		var t0 := Time.get_ticks_usec()
		cv._walk_records(lists, protos, {}, false, true, cv.build_serial)
		times.append(Time.get_ticks_usec() - t0)
		if k == 1:
			hits = int(ChunkView.counters.get("walk_shape_hits", 0))
		made.append(lists)
		cv.free()
	bad += _shape_compare(made[0], made[1], cold[0], cold[1], "trees")
	var n: int = cold[0].size()
	print("tree shapes: first walk of %d records (3/4 trees): off %.2f us/rec, on %.2f us/rec, %d hits, %d templates, %d differ" % [
		n, float(times[0]) / n, float(times[1]) / n, hits, ChunkView._tree_shapes.size(), bad])
	if hits < n / 2:
		print("tree shapes: too few hits (%d)" % hits)
		bad += 1
	# tree_xform against _model_transform, spot by spot (exact).
	var tv: ChunkView = ChunkView.new()
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 17
	var off := 0
	var fallen := 0
	for i in 20000:
		var pid := rng2.randi_range(1, 3)
		var proto2: ProtoDB.EntityProto = protos.entity(pid)
		var r2 = _shape_rec(world_script, 500000 + i, Vector2.ZERO, pid, 0, {})
		r2.fixed = Vector2i(rng2.randi_range(-2000000, 2000000), rng2.randi_range(-2000000, 2000000))
		r2.pos = Vector2(r2.fixed) / 256.0
		var g: Transform3D = tv._model_transform(proto2, r2)
		var c: Transform3D = nat.tree_xform(r2.fixed, r2.pos, ChunkView.NatureLooks.ready_shapes(proto2.name), yaws)
		if g.origin.y != 0.0 or g.basis.y.y < 0.99 * g.basis.get_scale().y:
			fallen += 1
		if g != c:
			off += 1
			if off < 6:
				print("tree shapes: %s %s: gd %s, native %s" % [proto2.name, r2.fixed, var_to_str(g), var_to_str(c)])
	tv.free()
	print("tree shapes: tree_xform vs _model_transform: %d of 20000 differ (%d fallen or tipped)" % [off, fallen])
	if off > 0 or fallen == 0:
		bad += 1
	ModelLibrary._resolved.clear()
	ModelLibrary._variants.clear()
	PipelineWarm._seen_mesh = {}
	ChunkView._shapes.clear()
	ChunkView._shape_counts.clear()
	ChunkView._tree_shapes.clear()
	ChunkView.walk_shape = shape_was
	ChunkView.tree_shape = tree_was
	Probing.on = probing_was
	return bad


## --native-walk-ext (perf audit S5a): rocks, plain and staged ore tiles, and records with covers / belt ends / an open
## underground pipe end in a chunk's first build, walked by collect_rows against _walk_rec alone and against
## collect_rows without the switch: the same instance lists (every transform bit for bit), record caches, far lists.
## Prints each kind's cost a record all three ways.
func _ext_parity(nat: Object, world_script: GDScript) -> int:
	if not nat.has_method(&"walk_ext"):
		print("walk ext: walk_ext not in this DLL, skipped")
		return 0
	var protos := ProtoDB.new()
	var kinds := [["rock-big", "simple-entity"], ["rock-huge", "simple-entity"], ["zz-mod-rock", "simple-entity"],
			["crude-oil", "resource"], ["iron-ore", "resource"], ["pipe", "pipe"], ["transport-belt", "transport-belt"],
			["pipe-to-ground", "pipe-to-ground"]]
	var rows: Array = []
	for i in kinds.size():
		rows.append([i + 1, kinds[i][0], kinds[i][1], -0.5, -0.5, 0.5, 0.5, 200, 100, 50, 1, 1])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	for i in 14:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		if i % 2 == 0:
			am.set_meta(ModelLods.ARRAYS_META, [])  # bakeable: merged far
		meshes.append(am)
	var seen := {}
	for m in meshes:
		seen[m] = true
	if ModelLibrary._variants_version != ModelLibrary.ModelPacks.version:
		ModelLibrary._variants.clear()
		ModelLibrary._variants_version = ModelLibrary.ModelPacks.version
	# iron-ore drawn as three scattered rocks (ModelLibrary.ore_rocks)
	var ore_saved: Dictionary = ModelLibrary._ore.duplicate()
	ModelLibrary._ore_follow()
	ModelLibrary._ore["iron-ore"] = [meshes[11], meshes[12], meshes[13]]
	# Stub cover and belt-end models: a pack "stub" with a pipe cover drawing the pipes, and the belt's start and end
	# pieces, so _add_covers and _add_belt_ends really add their pieces (their transforms are compared too).
	var MP = ModelLibrary.ModelPacks
	MP.wait()  # (a pack still unpacking makes ModelPacks.is_ready() false for a while: the stub pieces would wait)
	var packs_saved: Array = MP._active
	var configured_saved: bool = MP._configured
	var sources_saved: Dictionary = ModelLibrary._sources.duplicate()
	var cache_saved: Dictionary = ModelLibrary._cache.duplicate()
	var piece_meshes := {}
	for piece in ["pipe-cover@stub", "transport-belt-start", "transport-belt-end"]:
		var pm := ArrayMesh.new()
		pm.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		pm.set_meta(ModelLods.ARRAYS_META, [])
		piece_meshes[piece] = pm
		seen[pm] = true
		ModelLibrary._cache[piece] = pm
	MP._active = [MP._pack("stub", "dir", "stub", "/stub", "/stub", {"pipe-cover": "/stub/pipe-cover.glb"})]
	MP._configured = true
	for nm in ["pipe", "pipe-to-ground", "transport-belt-start", "transport-belt-end"]:
		ModelLibrary._sources[nm] = "gltf:/stub/" + nm + ".glb"
	var mk := func(seed: int, n: int, unit0: int, pids: Array) -> Array:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed
		var out: Array = []
		for i in n:
			var pid: int = pids[rng.randi_range(0, pids.size() - 1)]
			var extra := {}
			var dir := 0
			match pid:
				4, 5:
					var roll := rng.randf()
					if roll < 0.9:
						extra["a"] = int(pow(10.0, rng.randf_range(0.0, 4.6)))
					elif roll < 0.95:
						extra["a"] = rng.randf_range(1.0, 20000.0)  # (a float from JSON)
					elif roll < 0.98:
						pass  # no amount
					else:
						extra["a"] = "many"  # not a number: _walk_rec
				6, 8:
					extra["pc"] = rng.randi_range(0, 15)
					extra["pc_mod"] = true
					dir = rng.randi_range(0, 3) * 4
				7:
					dir = rng.randi_range(0, 3) * 4
			if rng.randf() < 0.1:
				extra["d"] = 1
			if rng.randf() < 0.01:
				extra["zz"] = 1  # unknown: _walk_rec
			var pos := Vector2(rng.randf_range(-60.0, 60.0), rng.randf_range(-60.0, 60.0))
			var r = _shape_rec(world_script, unit0 + i + 1, pos, pid, dir, extra)
			r.fixed = Vector2i(rng.randi_range(-15000, 15000), rng.randi_range(-15000, 15000))
			r.pos = Vector2(r.fixed) / 256.0
			if pid == 6 and rng.randf() < 0.6:
				r.covers = rng.randi_range(1, 15)
				r.cover_ports = [[Vector2(0.0, -0.5), 0, 0], [Vector2(0.5, 0.0), 4, 1], [Vector2(0.0, 0.5), 8, 2], [Vector2(-0.5, 0.0), 12, 3]]
			if pid == 7 and rng.randf() < 0.3:
				r.belt_ends = rng.randi_range(1, 3)
			out.append(r)
		return out
	if ModelLibrary._resolved_gen != ModelLibrary.generation:
		ModelLibrary._resolved.clear()
		ModelLibrary._resolved_gen = ModelLibrary.generation
	var probing_was: bool = Probing.on
	Probing.on = true
	var shape_was: bool = ChunkView.walk_shape
	var tree_was: bool = ChunkView.tree_shape
	var ext_was: bool = ChunkView.native_walk_ext
	var yaws: PackedFloat32Array = ChunkView.yaw_table(true)
	if yaws.size() != 65536 * 4:
		print("walk ext: yaw table %d values" % yaws.size())
		return 1
	var bad := 0
	var cases := [["rocks", [1, 2, 3]], ["plain ore", [4]], ["staged ore", [5]], ["pipes with covers", [6]],
			["belts with ends", [7]], ["underground pipes", [8]], ["mixed", [1, 2, 3, 4, 5, 6, 7, 8]]]
	for c: Array in cases:
		var warm: Array = []
		var cold: Array = []
		for copy in 3:
			warm.append(mk.call(3, 3000, 0, c[1]))
			cold.append(mk.call(5, 6000, 100000, c[1]))
		for list: Array in warm + cold:
			for r in list:
				var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
				var names := ModelLibrary.entity_models(proto.name, proto.type, r.extra, r.dir)
				var mkey: String = names[0] if names.size() == 1 else "|".join(names)
				if not ModelLibrary._resolved.has(mkey):
					var mi: int = (int(r.proto_id) * 3 + absi(hash(mkey)) % 3) % 11
					ModelLibrary._resolved[mkey] = [true, meshes[mi], [] if mi % 2 == 0 else [1]]
		var made: Array = []
		var times: Array = []
		var hits := 0
		var extras := 0
		# [GDScript alone, collect_rows without the switch, collect_rows with it]
		for k in 3:
			ChunkView.walk_shape = true
			ChunkView.tree_shape = true
			ChunkView.native_walk_ext = k == 2
			ChunkView._shape_nat_tried = false
			ChunkView._shape_nat = null
			ChunkView._shapes.clear()
			ChunkView._shape_counts.clear()
			ChunkView._tree_shapes.clear()
			PipelineWarm._seen_mesh = seen.duplicate()
			var wv: ChunkView = ChunkView.new()
			for r in warm[k]:
				wv.entities[r.key] = r
			if k == 0:
				_gd_walk_records(wv, ChunkView.DrawLists.new(), protos, {})
			else:
				wv._walk_records(ChunkView.DrawLists.new(), protos, {}, false, true, wv.build_serial)
			wv.free()
			var cv: ChunkView = ChunkView.new()
			for r in cold[k]:
				cv.entities[r.key] = r
			var lists := ChunkView.DrawLists.new()
			ChunkView.counters.erase("walk_shape_hits")
			ChunkView.counters.erase("walk_ext_extras")
			var t0 := Time.get_ticks_usec()
			if k == 0:
				_gd_walk_records(cv, lists, protos, {})
			else:
				cv._walk_records(lists, protos, {}, false, true, cv.build_serial)
			times.append(Time.get_ticks_usec() - t0)
			if k == 2:
				hits = int(ChunkView.counters.get("walk_shape_hits", 0))
				extras = int(ChunkView.counters.get("walk_ext_extras", 0))
			made.append(lists)
			cv.free()
		var diff := _shape_compare(made[0], made[2], cold[0], cold[2], "ext " + str(c[0]))
		if c[0] == "pipes with covers" or c[0] == "belts with ends":
			var piece_n := 0
			for side: ChunkView.DrawPart in [made[0].keep, made[0].merge]:
				for piece in piece_meshes:
					piece_n += (side.by_model.get(piece_meshes[piece], []) as Array).size()
			if piece_n == 0:
				print("walk ext (%s): the stub cover / belt-end models added no pieces" % c[0])
				bad += 1
		diff += _ext_lists_equal(made[0], made[2], "ext " + str(c[0]))
		var base_hits := 0
		var n: int = cold[0].size()
		print("walk ext (%s): first walk of %d records: gd %.2f us/rec, collect_rows %.2f us/rec, with the switch %.2f us/rec; %d hits, %d pieces added after, %d differ" % [
			c[0], n, float(times[0]) / n, float(times[1]) / n, float(times[2]) / n, hits, extras, diff])
		bad += diff
		if c[0] != "mixed" and hits + extras < n / 3:
			print("walk ext (%s): too few hits (%d, %d)" % [c[0], hits, extras])
			bad += 1
	# The switch off is the old path: no hits, and ctx[11..12] never given.
	ChunkView.native_walk_ext = false
	ChunkView._shapes.clear()
	ChunkView._shape_counts.clear()
	ChunkView._tree_shapes.clear()
	PipelineWarm._seen_mesh = {}
	ModelLibrary._resolved.clear()
	ModelLibrary._variants.clear()
	ModelLibrary._ore = ore_saved
	ChunkView.walk_shape = shape_was
	ChunkView.tree_shape = tree_was
	ChunkView.native_walk_ext = ext_was
	MP._active = packs_saved
	MP._configured = configured_saved
	ModelLibrary._sources = sources_saved
	ModelLibrary._cache = cache_saved
	Probing.on = probing_was
	return bad


## Every mesh's transforms in both lists compared as sorted text (a scattered ore tile adds several of one mesh for
## one record, which _shape_instances' record keys can't tell apart).
func _ext_lists_equal(a: ChunkView.DrawLists, b: ChunkView.DrawLists, tag: String) -> int:
	var bad := 0
	for side in ["keep", "merge"]:
		var pa: ChunkView.DrawPart = a.keep if side == "keep" else a.merge
		var pb: ChunkView.DrawPart = b.keep if side == "keep" else b.merge
		for m in pa.by_model:
			var xa: Array = (pa.by_model[m] as Array).map(func(t): return var_to_str(t))
			var xb: Array = (pb.by_model.get(m, []) as Array).map(func(t): return var_to_str(t))
			xa.sort()
			xb.sort()
			if xa != xb:
				bad += 1
				print("%s %s: the transforms of mesh %d differ (%d vs %d)" % [tag, side, m.get_instance_id(), xa.size(), xb.size()])
		if pa.by_model.size() != pb.by_model.size():
			bad += 1
			print("%s %s: %d meshes vs %d" % [tag, side, pa.by_model.size(), pb.by_model.size()])
	if a.ore_near.size() != b.ore_near.size():
		bad += 1
		print("%s: ore_near sizes differ" % tag)
	for m in a.ore_near:
		if a.ore_near[m] != b.ore_near.get(m):
			bad += 1
			print("%s: ore_near of %d differs (%s vs %s)" % [tag, m.get_instance_id(), a.ore_near[m], b.ore_near.get(m)])
	return bad


## A record the shape table can take (no tree, paint, own pack, unknown key, cargo or covers).

func _hittable(r) -> bool:
	if int(r.proto_id) == 9 or r.covers != 0:
		return false
	for k in ["col", "zz", ModelLibrary.PACK_KEY, "cb", "hid"]:
		if r.extra.has(k):
			return false
	return not (int(r.proto_id) == 11 and r.extra.has("fa"))


func _shape_rec(world_script: GDScript, unit: int, pos: Vector2, pid: int, dir: int, extra: Dictionary):
	var r = world_script.Rec.new()
	r.unit = unit
	r.key = unit if unit % 5 != 0 else "x:%d" % unit
	r.proto_id = pid
	r.pos = pos
	r.fixed = Vector2i(roundi(pos.x * 256.0), roundi(pos.y * 256.0))
	r.dir = dir
	r.extra = extra
	return r


## Two first walks' lists and record caches compared: exact but for the rings (1e-5).
func _shape_compare(a: ChunkView.DrawLists, b: ChunkView.DrawLists, ra: Array, rb: Array, tag: String) -> int:
	var bad := 0
	for side in ["keep", "merge"]:
		var pa: ChunkView.DrawPart = a.keep if side == "keep" else a.merge
		var pb: ChunkView.DrawPart = b.keep if side == "keep" else b.merge
		var ia := _shape_instances(pa)
		var ib := _shape_instances(pb)
		if ia.size() != ib.size():
			print("walk shapes (%s) %s: %d instances vs %d" % [tag, side, ia.size(), ib.size()])
			bad += 1
		for k in ia:
			var x: Array = ia[k]
			var y: Variant = ib.get(k)
			if y == null or x[0] != y[0] or x[1] != y[1] or x[2] != y[2]:
				bad += 1
				if bad < 6:
					print("walk shapes (%s) %s: %s\n  gd     %s\n  shapes %s" % [tag, side, k, x, y])
		for m in pa.parts_by_model:
			if not pb.parts_by_model.has(m) or pa.parts_by_model[m] != pb.parts_by_model[m]:
				bad += 1
				print("walk shapes (%s) %s: parts of %d" % [tag, side, m.get_instance_id()])
		if pa.parts_by_model.size() != pb.parts_by_model.size():
			bad += 1
		var sa: Array = pa.switchable.keys().map(func(k): return str(k))
		var sb: Array = pb.switchable.keys().map(func(k): return str(k))
		sa.sort()
		sb.sort()
		if sa != sb:
			bad += 1
			print("walk shapes (%s) %s: switchable differ" % [tag, side])
		if pa.belt_kinds != pb.belt_kinds or (not pa.belt_kinds.is_empty() and (pa.belt_lo != pb.belt_lo or pa.belt_hi != pb.belt_hi)):
			bad += 1
			print("walk shapes (%s) %s: belt kinds / bounds differ" % [tag, side])
		if pa.waiting != pb.waiting or pa.painted.size() != pb.painted.size():
			bad += 1
			print("walk shapes (%s) %s: waiting / painted differ" % [tag, side])
		if not _rings_close(pa.rings, pb.rings):
			bad += 1
			print("walk shapes (%s) %s: rings differ (%d vs %d)" % [tag, side, pa.rings.size(), pb.rings.size()])
		if not _rings_close(ContactShade.joined(pa.rings), ContactShade.joined(pb.rings)):
			bad += 1
			print("walk shapes (%s) %s: joined rings differ" % [tag, side])
	if a.w_off != b.w_off or a.waiting != b.waiting:
		bad += 1
		print("walk shapes (%s): w_off / waiting differ" % tag)
	for m in a.far_xf:
		var fa: Array = (a.far_xf[m] as Array).map(func(t): return var_to_str(t))
		var fb: Array = (b.far_xf.get(m, []) as Array).map(func(t): return var_to_str(t))
		fa.sort()
		fb.sort()
		if fa != fb or a.far_type[m] != b.far_type.get(m) or a.far_parts[m] != b.far_parts.get(m):
			bad += 1
			print("walk shapes (%s): far lists of %d differ" % [tag, m.get_instance_id()])
	if a.far_xf.size() != b.far_xf.size():
		bad += 1
	var sla: Array = a.far_slow.map(func(r): return str(r.key))
	var slb: Array = b.far_slow.map(func(r): return str(r.key))
	sla.sort()
	slb.sort()
	if sla != slb:
		bad += 1
		print("walk shapes (%s): far_slow differ (%d vs %d)" % [tag, sla.size(), slb.size()])
	# The record caches as _walk_rec fills them.
	for i in ra.size():
		var x = ra[i]
		var y = rb[i]
		if x.cache_gen != y.cache_gen or x.cache_mesh != y.cache_mesh or x.cache_parts != y.cache_parts or x.cache_xform != y.cache_xform \
				or x.cache_is_belt != y.cache_is_belt or x.cache_belt_kind != y.cache_belt_kind or (x.cache_row == null) != (y.cache_row == null) \
				or (x.cache_rings == null) != (y.cache_rings == null) or (x.cache_rings != null and not _rings_close(x.cache_rings, y.cache_rings)):
			bad += 1
			if bad < 12:
				print("walk shapes (%s): record %s cache differs: gen %d/%d xform %s / %s" % [tag, x.key, x.cache_gen, y.cache_gen, x.cache_xform, y.cache_xform])
		elif x.cache_row != null:
			var cx: Array = x.cache_row
			var cy: Array = y.cache_row
			if cx[0] != cy[0] or cx[1] != cy[1] or cx[2] != cy[2] or cx[3] != cy[3] or cx[4] != cy[4] or not _rings_close(cx[5], cy[5]):
				bad += 1
				print("walk shapes (%s): record %s cache_row differs" % [tag, x.key])
	return bad


## A part's instances: "mesh id / record key" -> [Transform3D, type, parts].
func _shape_instances(p: ChunkView.DrawPart) -> Dictionary:
	var out := {}
	for m in p.by_model:
		var xs: Array = p.by_model[m]
		var rs: Array = p.recs_by_model[m]
		for i in xs.size():
			out["%d %s" % [m.get_instance_id(), rs[i][0].key]] = [xs[i], rs[i][1], p.parts_by_model[m]]
	return out


## Two ring lists the same but for float rounding (1e-5), order aside.
func _rings_close(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	var sb: Array = b.duplicate()
	var by_x := func(x: Array, y: Array) -> bool: return float(x[0]) < float(y[0])
	sb.sort_custom(by_x)
	var xs := PackedFloat64Array()
	for g: Array in sb:
		xs.append(float(g[0]))
	var used := {}
	for x: Array in a:
		var j := xs.bsearch(float(x[0]) - 1e-5)
		var found := false
		while j < sb.size() and xs[j] <= float(x[0]) + 1e-5:
			if not used.has(j) and _ring_close(x, sb[j]):
				used[j] = true
				found = true
				break
			j += 1
		if not found:
			return false
	return true


func _ring_close(x: Array, y: Array) -> bool:
	if x.size() != y.size():
		return false
	for j in x.size():
		var u: Variant = x[j]
		var v: Variant = y[j]
		if u is float or v is float:
			if absf(float(u) - float(v)) > 1e-5:
				return false
		elif u is Transform3D and v is Transform3D:
			var tu: Transform3D = u
			var tv: Transform3D = v
			if tu.basis != tv.basis or tu.origin.distance_to(tv.origin) > 1e-5:
				return false
		elif u != v:
			return false
	return true


## --build-walk-worker (walk-t5): a chunk's records' pass with its rows made on a job thread against the main thread's
## (the switch off) on copies of the same records: the lists exactly equal in order (every model's transforms
## packed byte for byte, its records, rings, switchable, belt kinds and bounds, far lists, w_off) and every record's
## cache; with no deadline (the job waited for), a deadline in the past (the build waits for the job, resumed as
## world.gd does), a record edited while the job ran (that slice and the rest live) and one edited between slices;
## on the job pool and with --job-pool=off. A chunk retired while its job runs lets the job go.
func _walk_job_parity(world_script: GDScript) -> int:
	var protos := ProtoDB.new()
	var kinds := [["transport-belt", "transport-belt", 1], ["underground-belt", "underground-belt", 1], ["pipe", "pipe", 1],
		["pipe-to-ground", "pipe-to-ground", 1], ["stone-wall", "wall", 1], ["rail-signal", "rail-signal", 1],
		["assembling-machine-1", "assembling-machine", 3], ["inserter", "inserter", 1], ["tree-01", "tree", 1],
		["train-stop", "train-stop", 2], ["electric-mining-drill", "mining-drill", 3], ["wooden-chest", "container", 1],
		["gate", "gate", 1]]
	var rows: Array = []
	for i in kinds.size():
		var h: float = float(kinds[i][2]) * 0.5
		rows.append([i + 1, kinds[i][0], kinds[i][1], -h, -h, h, h, 200, 100, 50, kinds[i][2], kinds[i][2]])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	for i in (kinds.size() + 1) * 3:
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		if i % 2 == 0:
			am.set_meta(ModelLods.ARRAYS_META, [])
		if i % 5 == 1 or i % 5 == 4:
			am.set_meta(ContactShade.META, [[Rect2(-0.4, -0.45, 0.8, 0.9), 0.1], [Rect2(0.15, -0.5, 0.3, 0.2), 0.05]])
		if i % 5 == 2:
			am.set_meta(ContactShade.MASK_META, [Rect2(-1.2, -0.9, 2.4, 1.8), 3, -1])
		meshes.append(am)
	var part_lists: Array = [[], [], [1, 2]]
	var seen := {}
	for i in meshes.size():
		if i % 7 != 5:
			seen[meshes[i]] = true
	if ModelLibrary._variants_version != ModelLibrary.ModelPacks.version:
		ModelLibrary._variants.clear()
		ModelLibrary._variants_version = ModelLibrary.ModelPacks.version
	ModelLibrary._variants["assembling-machine-1"] = ["assembling-machine-1@p", "assembling-machine-1-1@p", "assembling-machine-1-2@p"]
	ModelLibrary._variants["inserter"] = ["inserter@p", "inserter-1@p"]
	if ModelLibrary._resolved_gen != ModelLibrary.generation:
		ModelLibrary._resolved.clear()
		ModelLibrary._resolved_gen = ModelLibrary.generation
	var working := {}
	for u in range(1, 6000, 3):
		working[u] = 5 if u % 2 == 0 else 1  # some switched off, some working
	var shape_was: bool = ChunkView.walk_shape
	var walk_was: bool = ChunkView.build_walk_worker
	# (--tree-shape off here: the walk job, off by default, leaves trees to _walk_rec, so a mesh mixing tree hits and
	# slow trees lists them in another order than collect_rows does: the same rows. _tree_parity covers trees.)
	var tree_was: bool = ChunkView.tree_shape
	ChunkView.tree_shape = false
	# (--native-walk-ext off here for the same reason: the job leaves a record with covers or belt ends to _walk_rec,
	# collect_rows takes it in its place: the same rows, another order. _ext_parity covers those.)
	var ext_was: bool = ChunkView.native_walk_ext
	ChunkView.native_walk_ext = false
	var probing_was: bool = Probing.on
	ChunkView.walk_shape = true
	ChunkView._shape_nat_tried = false
	ChunkView._shape_nat = null
	ChunkView._shapes.clear()
	ChunkView._shape_counts.clear()
	PipelineWarm._seen_mesh = seen.duplicate()
	Probing.on = true
	# Every model resolved, then a warm chunk of the same records: every shape the cold walks meet is known (a slow
	# record adding one mid-walk would move later hits between the two paths' slices: same rows, other order).
	_resolve_all(protos, _job_recs(world_script), meshes, part_lists)
	ChunkView.build_walk_worker = false
	var wv: ChunkView = ChunkView.new()
	for r in _job_recs(world_script):
		wv.entities[r.key] = r
	wv._walk_records(ChunkView.DrawLists.new(), protos, working, false, true, wv.build_serial)
	wv.free()
	var bad := 0
	# Cases: "sync" no deadline; "frames" a deadline in the past; "edit_wait" a record edited while the job runs;
	# "edit_slice" one edited after the first slice was merged.
	for pool in ["on", "off"]:
		JobPool.set_mode(pool)
		for how in ["sync", "frames", "edit_wait", "edit_slice"]:
			var main_recs: Array = _job_recs(world_script)
			var job_recs: Array = _job_recs(world_script)
			var edit_at := -1
			var mv: ChunkView = ChunkView.new()
			for r in main_recs:
				mv.entities[r.key] = r
			var jv: ChunkView = ChunkView.new()
			for r in job_recs:
				jv.entities[r.key] = r
			ChunkView.build_walk_worker = true
			var jl := ChunkView.DrawLists.new()
			var before: Dictionary = ChunkView.counters.duplicate()
			var resumes := 0
			if how == "sync":
				jv._walk_records(jl, protos, working, false, true, jv.build_serial)
			elif how == "frames" and pool == "on":
				# Its snapshot read a slice a wait (walk-t5b): resumed between them as world.gd does.
				jv._until = Time.get_ticks_usec() - 1
				jv._walk_records(jl, protos, working, false, true, jv.build_serial)
				var snaps := 0
				while jv.building and jv._walk_id < 0 and snaps < 100:
					snaps += 1
					jv.resume_build(Time.get_ticks_usec() - 1)
				if snaps < 3:
					print("walk job: the snapshot waited %d times for %d records (3 slices a wait expected)" % [snaps, job_recs.size()])
					bad += 1
				while jv.building:
					if jv.walk_waiting():
						OS.delay_usec(200)
						continue
					resumes += 1
					jv.resume_build(Time.get_ticks_usec() - 1)
			else:
				jv._until = Time.get_ticks_usec() - 1  # past: every wait taken
				jv._walk_records(jl, protos, working, false, true, jv.build_serial)
				if how == "edit_wait":
					edit_at = _job_edit_target(job_recs, 0)
					if edit_at >= 0:
						_job_edit(job_recs[edit_at])
				var guard := 0
				while jv.building and guard < 1000000:
					guard += 1
					if jv.walk_waiting():
						OS.delay_usec(200)
						continue
					resumes += 1
					if how == "edit_slice" and edit_at < 0 and _job_merged_any(job_recs, ChunkView.COLLECT_SLICE):
						edit_at = _job_edit_target(job_recs, ChunkView.COLLECT_SLICE * 2)
						if edit_at >= 0:
							_job_edit(job_recs[edit_at])
					jv.resume_build(Time.get_ticks_usec() - 1)
			var jobs := int(ChunkView.counters.get("walk_jobs", 0)) - int(before.get("walk_jobs", 0))
			var stale := int(ChunkView.counters.get("walk_stale", 0)) - int(before.get("walk_stale", 0))
			# The main thread's walk on the same records, the edit (if any) made before it.
			if edit_at >= 0:
				_job_edit(main_recs[edit_at])
			ChunkView.build_walk_worker = false
			var ml := ChunkView.DrawLists.new()
			mv._walk_records(ml, protos, working, false, true, mv.build_serial)
			var diff := _job_compare(ml, jl, main_recs, job_recs)
			# (--job-pool=off: no walk job at all, walked as before: walk-t5b)
			var want_jobs := 1 if pool == "on" else 0
			var want_stale := 1 if how.begins_with("edit") and pool == "on" else 0
			if jobs != want_jobs or stale != want_stale or (how.begins_with("edit") and edit_at < 0 and pool == "on"):
				print("walk job (%s, pool %s): %d jobs, %d stale, edit at %d" % [how, pool, jobs, stale, edit_at])
				diff += 1
			print("walk job (%s, pool %s): %d records, %d resumes, edit at %d, %d stale, %d differ" % [how, pool, job_recs.size(), resumes, edit_at, stale, diff])
			bad += diff
			mv.free()
			jv.free()
	bad += _walk_job_stuck(world_script, protos, working)
	bad += _walk_job_world_freed(world_script, protos, working)
	# A chunk retired while its job runs: the job let go, none left counted.
	JobPool.set_mode("on")
	ChunkView.build_walk_worker = true
	var live_before := ChunkView._walk_jobs_live
	var rv: ChunkView = ChunkView.new()
	for r in _job_recs(world_script):
		rv.entities[r.key] = r
	rv._until = Time.get_ticks_usec() - 1
	rv._walk_records(ChunkView.DrawLists.new(), protos, working, false, true, rv.build_serial)
	var rg := 0
	while rv.building and rv._walk_id < 0 and rg < 100:  # (its snapshot read a slice a wait)
		rg += 1
		rv.resume_build(Time.get_ticks_usec() - 1)
	var had := rv._walk_id >= 0
	rv.retire()
	if not had or rv._walk_id != -1 or ChunkView._walk_jobs_live != live_before:
		print("walk job: retire while running: had %s, id %d, live %d (was %d)" % [had, rv._walk_id, ChunkView._walk_jobs_live, live_before])
		bad += 1
	rv.free()
	JobPool.quit()
	ModelLibrary._resolved.clear()
	ModelLibrary._variants.clear()
	PipelineWarm._seen_mesh = {}
	ChunkView._shapes.clear()
	ChunkView._shape_counts.clear()
	ChunkView.walk_shape = shape_was
	ChunkView.build_walk_worker = walk_was
	ChunkView.tree_shape = tree_was
	ChunkView.native_walk_ext = ext_was
	Probing.on = probing_was
	return bad


## The walk job tests' records: three slices and a bit, every kind (_shape_recs), the same each call.
func _job_recs(world_script: GDScript) -> Array:
	return _shape_recs(world_script, 31, ChunkView.COLLECT_SLICE * 3 + 77, 0)


func _resolve_all(protos: ProtoDB, recs: Array, meshes: Array, part_lists: Array) -> void:
	for r in recs:
		var proto: ProtoDB.EntityProto = protos.entity(r.proto_id)
		var names := ModelLibrary.entity_models(proto.name, proto.type, r.extra, r.dir)
		var mkey: String = names[0] if names.size() == 1 else "|".join(names)
		if not ModelLibrary._resolved.has(mkey):
			var hh := absi(hash(mkey))
			var mi: int = int(r.proto_id) * 3 + hh % 3
			ModelLibrary._resolved[mkey] = [true, meshes[mi], part_lists[mi % part_lists.size()]]


## The first record from `from` on that the snapshot took from a shape template (cache_gen SNAP_MARK, -2), a chest
## first (its turned shape is known too).
func _job_edit_target(recs: Array, from: int) -> int:
	for i in range(from, recs.size()):
		if int(recs[i].cache_gen) == -2 and int(recs[i].proto_id) == 12:
			return i
	for i in range(from, recs.size()):
		if int(recs[i].cache_gen) == -2:
			return i
	return -1


## An edit as world.gd makes one: the record turned, its cache dropped.
func _job_edit(r) -> void:
	r.dir = (int(r.dir) + 4) % 16
	r.cache_gen = -1


## Two walks' lists compared in order (each model's packed transforms byte for byte) and the records' caches.
func _job_compare(a: ChunkView.DrawLists, b: ChunkView.DrawLists, ra: Array, rb: Array) -> int:
	var bad := 0
	var la := _job_rows(a)
	var lb := _job_rows(b)
	for k in la:
		if la[k] != lb.get(k):
			bad += 1
			if bad <= 4:
				print("walk job: %s differs\n  main %s\n  job  %s" % [k, str(la[k]).left(300), str(lb.get(k)).left(300)])
	if la.size() != lb.size():
		bad += 1
		print("walk job: %d vs %d rows" % [la.size(), lb.size()])
	for i in ra.size():
		var x = ra[i]
		var y = rb[i]
		if int(x.cache_gen) != int(y.cache_gen) or x.cache_mesh != y.cache_mesh or x.cache_xform != y.cache_xform \
				or x.cache_parts != y.cache_parts or x.cache_is_belt != y.cache_is_belt or x.cache_belt_kind != y.cache_belt_kind \
				or str(x.cache_rings) != str(y.cache_rings) or str(x.cache_row) != str(y.cache_row):
			bad += 1
			if bad <= 6:
				print("walk job: record %s's cache differs (gen %d vs %d)" % [x.key, x.cache_gen, y.cache_gen])
	return bad


## A DrawLists in order: per side and model its packed buffer (bytes), records and parts; rings, switchable, belt
## kinds and bounds, far lists and w_off as they were appended.
func _job_rows(l: ChunkView.DrawLists) -> Dictionary:
	var out := {}
	for side in [["keep", l.keep], ["merge", l.merge]]:
		var p: ChunkView.DrawPart = side[1]
		var tag: String = side[0]
		var models: Array = []
		for m in p.by_model:
			var id := "%s %d" % [tag, (m as Object).get_instance_id()]
			models.append(id)
			out[id + " buf"] = ChunkView.ChunkPrepJob.pack_buffer(p.by_model[m], [], false, false).to_byte_array()
			out[id + " recs"] = (p.recs_by_model[m] as Array).map(func(e: Array) -> String: return "%s %s" % [e[0].key, e[1]])
			out[id + " parts"] = str(p.parts_by_model[m])
		out[tag + " models"] = models
		out[tag + " rings"] = str(p.rings)
		out[tag + " switchable"] = str(p.switchable.keys())
		var bk: Array = []
		for m in p.belt_kinds:
			bk.append("%d %s" % [(m as Object).get_instance_id(), p.belt_kinds[m]])
		out[tag + " belt_kinds"] = bk
		out[tag + " belt_box"] = str([p.belt_lo, p.belt_hi])
		out[tag + " waiting"] = p.waiting
	var far: Array = []
	for m in l.far_xf:
		var mid: int = (m as Object).get_instance_id()
		far.append("%d %s %s %d" % [mid, l.far_type[m], l.far_parts[m], (l.far_xf[m] as Array).size()])
		out["far buf %d" % mid] = ChunkView.ChunkPrepJob.pack_buffer(l.far_xf[m], [], false, false).to_byte_array()
	out["far"] = far
	out["far_slow"] = l.far_slow.map(func(r) -> String: return str(r.key))
	out["w_off"] = str(l.w_off)
	out["waiting"] = l.waiting
	return out


## A native test job keeping the pool's NEAR thread busy `usec`, as a JobPool id (perf S3: pool ids carry POOL_BIT
## and are known by the pool generation that made them; a raw serial passed to JobPool.finish was taken for a
## WorkerThreadPool task).
func _pool_blocker(usec: int) -> int:
	var id := int(JobPool._pool.call("submit_test", usec, 0, JobPool.NEAR)) | JobPool.POOL_BIT
	JobPool._pooled[id] = JobPool._gen
	return id


## walk-t5b: a walk job still queued WALK_STUCK_FRAMES frames on (a 1-thread pool busy with a long job) runs on the
## main thread when the build is resumed, the same lists as the main path.
func _walk_job_stuck(world_script: GDScript, protos: ProtoDB, working: Dictionary) -> int:
	JobPool.set_mode("1")
	ChunkView.build_walk_worker = true
	JobPool.native()
	var blocker := _pool_blocker(400000)  # the only thread busy 0.4 s
	var main_recs: Array = _job_recs(world_script)
	var job_recs: Array = _job_recs(world_script)
	var jv: ChunkView = ChunkView.new()
	for r in job_recs:
		jv.entities[r.key] = r
	var jl := ChunkView.DrawLists.new()
	var before: Dictionary = ChunkView.counters.duplicate()
	jv._until = Time.get_ticks_usec() - 1
	jv._walk_records(jl, protos, working, false, true, jv.build_serial)
	var guard := 0
	while jv.building and jv._walk_id < 0 and guard < 100:
		guard += 1
		jv.resume_build(Time.get_ticks_usec() - 1)
	var waiting_first := jv.walk_waiting()
	jv._walk_frame -= ChunkView.WALK_STUCK_FRAMES  # (as if two frames went by)
	var waiting_later := jv.walk_waiting()
	var t0 := Time.get_ticks_usec()
	while jv.building and guard < 100000:
		guard += 1
		jv.resume_build(Time.get_ticks_usec() - 1)
	var took := Time.get_ticks_usec() - t0
	var inline := int(ChunkView.counters.get("walk_inline", 0)) - int(before.get("walk_inline", 0))
	ChunkView.build_walk_worker = false
	var mv: ChunkView = ChunkView.new()
	for r in main_recs:
		mv.entities[r.key] = r
	var ml := ChunkView.DrawLists.new()
	mv._walk_records(ml, protos, working, false, true, mv.build_serial)
	var bad := _job_compare(ml, jl, main_recs, job_recs)
	print("walk job (stuck on a 1-thread pool): waiting %s then %s, %d inline, done in %d us, %d differ" % [waiting_first, waiting_later, inline, took, bad])
	if not waiting_first or waiting_later or inline != 1 or took > 300000:
		bad += 1
	JobPool.finish(blocker)
	mv.free()
	jv.free()
	JobPool.set_mode("on")
	return bad


## walk-t5b: a world freed with a chunk still waiting for its walk job (world.gd _exit_tree, no reset()) lets the
## job go: none left counted, the pool empty once drained.
func _walk_job_world_freed(world_script: GDScript, protos: ProtoDB, working: Dictionary) -> int:
	JobPool.set_mode("1")
	ChunkView.build_walk_worker = true
	JobPool.native()
	var blocker := _pool_blocker(200000)
	var live_before := ChunkView._walk_jobs_live
	var w: Node3D = world_script.new()
	root.add_child(w)
	var cv: ChunkView = ChunkView.new()
	for r in _job_recs(world_script):
		cv.entities[r.key] = r
	w.chunks[Vector2i(5, 5)] = cv
	cv._until = Time.get_ticks_usec() - 1
	cv._walk_records(ChunkView.DrawLists.new(), protos, working, false, true, cv.build_serial)
	var guard := 0
	while cv.building and cv._walk_id < 0 and guard < 100:
		guard += 1
		cv.resume_build(Time.get_ticks_usec() - 1)
	var had := cv._walk_id >= 0 and cv.walk_waiting()
	root.remove_child(w)  # its _exit_tree, as end_game's queue_free
	var live_after := ChunkView._walk_jobs_live
	JobPool.finish(blocker)
	var t_end := Time.get_ticks_msec() + 2000
	while JobPool.pending() > 0 and Time.get_ticks_msec() < t_end:
		JobPool.pump()
		OS.delay_usec(500)
	var left := JobPool.pending()
	w.free()
	var bad := 0
	if not had or live_after != live_before or cv._walk_id != -1 or left != 0:
		print("walk job: world freed: had %s, live %d (was %d), id %d, %d jobs left" % [had, live_after, live_before, cv._walk_id, left])
		bad += 1
	else:
		print("walk job (world freed while waiting): job let go, 0 left")
	cv.free()
	JobPool.set_mode("on")
	return bad


## Whether a record of the first `n` has its cache written (the walk's first slice merged), for the edit between slices.
func _job_merged_any(recs: Array, n: int) -> bool:
	for i in mini(n, recs.size()):
		if int(recs[i].cache_gen) == ModelLibrary.generation:
			return true
	return false


## P8: native collect_rows matches _walk_rec for painted turret types and --turret-color=off.
func _painted_turret_parity(world_script: GDScript) -> int:
	var protos := ProtoDB.new()
	var kinds := [
		["gun-turret", "ammo-turret", 2],
		["laser-turret", "electric-turret", 2],
		["flamethrower-turret", "fluid-turret", 2],
		["artillery-turret", "artillery-turret", 3],
		["train-stop", "train-stop", 2],
	]
	var rows: Array = []
	for i in kinds.size():
		var h: float = float(kinds[i][2]) * 0.5
		rows.append([i + 1, kinds[i][0], kinds[i][1], -h, -h, h, h, 200, 100, 50, kinds[i][2], kinds[i][2]])
	protos.add_entities(rows)
	var meshes: Array = []
	var box_arrays := BoxMesh.new().get_mesh_arrays()
	var seen := {}
	for i in kinds.size():
		var am := ArrayMesh.new()
		am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box_arrays)
		meshes.append(am)
		seen[am] = true
	if ModelLibrary._resolved_gen != ModelLibrary.generation:
		ModelLibrary._resolved.clear()
		ModelLibrary._resolved_gen = ModelLibrary.generation
	var was_tc := ChunkView.turret_color
	var was_fc_tc := FarChunks.turret_color
	var was_ext := ChunkView.native_walk_ext
	var was_shape := ChunkView.walk_shape
	ChunkView.native_walk_ext = true
	ChunkView.walk_shape = true
	var bad := 0
	for tc_on in [true, false]:
		ChunkView.turret_color = tc_on
		FarChunks.turret_color = tc_on
		var made: Array = []
		for native in [false, true]:
			ChunkView._shapes.clear()
			ChunkView._shape_counts.clear()
			PipelineWarm._seen_mesh = seen.duplicate()
			var cv: ChunkView = ChunkView.new()
			for i in kinds.size():
				var kname: String = kinds[i][0]
				var ktype: String = kinds[i][1]
				var mkey: String = ModelLibrary.entity_models(kname, ktype, {}, 0)[0]
				ModelLibrary._resolved[mkey] = [true, meshes[i], []]
				var r = world_script.Rec.new()
				r.unit = 50000 + i
				r.key = r.unit
				r.proto_id = i + 1
				r.pos = Vector2(float(i * 4) + 1.0, 1.0)
				r.fixed = Vector2i(int(r.pos.x * 256.0), int(r.pos.y * 256.0))
				r.dir = 0
				r.extra = {"col": [30, 144, 255]}
				cv.entities[r.key] = r
			var lists := ChunkView.DrawLists.new()
			if native:
				cv._walk_records(lists, protos, {}, false, true, cv.build_serial)
			else:
				_gd_walk_records(cv, lists, protos, {})
			made.append(lists)
			# Old saves and records without a placing user can have no col field at all.
			# They need the same player-paint marker as painted batches. Stops stay independent.
			if native:
				for rec in cv.entities.values():
					rec.extra = {}
				cv.collect_entities(protos, {})
				var tinted := 0
				for want in cv._prep_pending.wants:
					if want.paint.a > 0.0 and want.paint_from == -2000.0:
						tinted += 1
				if tinted != (4 if tc_on else 0):
					print("live turret markers without col (tc=%s): got %d" % [tc_on, tinted])
					bad += 1
			cv.free()
		for side_name in ["keep", "merge"]:
			var pa: ChunkView.DrawPart = made[0].get(side_name)
			var pb: ChunkView.DrawPart = made[1].get(side_name)
			if pa.painted.size() != pb.painted.size() or pa.by_model.size() != pb.by_model.size():
				bad += 1
				print("painted turret parity (tc=%s %s): painted %d/%d by_model %d/%d" % [tc_on, side_name, pa.painted.size(), pb.painted.size(), pa.by_model.size(), pb.by_model.size()])
		var expected_painted := 5 if tc_on else 1
		if made[1].keep.painted.size() != expected_painted:
			bad += 1
			print("painted turret parity (tc=%s): expected %d painted keep entries, got %d" % [tc_on, expected_painted, made[1].keep.painted.size()])
	ChunkView.turret_color = was_tc
	FarChunks.turret_color = was_fc_tc
	ChunkView.native_walk_ext = was_ext
	ChunkView.walk_shape = was_shape
	return bad
