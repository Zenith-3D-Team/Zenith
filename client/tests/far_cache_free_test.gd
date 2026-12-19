extends SceneTree
## pa-s6a: --cache-free-later (FarMergeCache evictions go through FreeLater, O(1) oldest) and --far-aabb-cache
## (a merge's bounds read on the job thread and handed to GroundHeight.hold_mesh).
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> -s res://tests/far_cache_free_test.gd

const FarMergeCache := preload("res://scripts/world/far_merge_cache.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const FreeLater := preload("res://scripts/world/free_later.gd")
const GroundHeight := preload("res://scripts/world/ground_height.gd")

var _fails := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1


func _mesh() -> ArrayMesh:
	var m := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-1, 0, -2), Vector3(3, 1, 0), Vector3(0, 5, 4)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


## Entries share one mesh: thousands of distinct meshes made and freed in a tight loop with no frames between
## crashed the dummy renderer with the render thread on its own (1 run in ~10, in the free; not the code's).
func _fill(c: FarMergeCache, prefix: String, n: int, shared: ArrayMesh = null) -> void:
	for i in n:
		var e := FarMergeCache.Entry.new()
		e.key = "%s%d" % [prefix, i]
		e.bytes = 1
		e.mesh = shared if shared != null else _mesh()
		c.put(e)


func _run() -> void:
	var keep := [FarMergeCache.max_count, FarMergeCache.max_bytes, FarMergeCache.free_later_on, FreeLater.on]
	FarMergeCache.max_count = 1024
	FarMergeCache.max_bytes = 1 << 30
	FreeLater.on = true
	var results := {}
	var shared := _mesh()
	for mode in [true, false]:
		FarMergeCache.free_later_on = mode
		var c := FarMergeCache.new()
		_fill(c, "k", 1024, shared)
		var w0 := FreeLater.waiting()
		var t := Time.get_ticks_usec()
		_fill(c, "m", 512, shared)
		results[mode] = Time.get_ticks_usec() - t
		var added := FreeLater.waiting() - w0
		check(c.size() == 1024 and not c.has("k0") and c.has("m511"), "mode %s: LRU keeps the newest 1024, oldest gone" % mode)
		if mode:
			check(added == 512, "on: 512 evicted meshes wait in FreeLater (%d)" % added)
			c.clear()
			check(FreeLater.waiting() - w0 == 512 + 1024, "on: clear() hands every mesh to FreeLater")
		else:
			check(added == 0, "off: nothing handed to FreeLater (%d)" % added)
		while FreeLater.waiting() > 0:
			FreeLater.step()
	print("512 evicting puts into 1024 entries (headless): on %d us, off %d us" % [results[true], results[false]])
	# A few distinct meshes through the eviction and FreeLater's drain: really freed, nothing left waiting.
	FarMergeCache.max_count = 4
	FarMergeCache.free_later_on = true
	var small := FarMergeCache.new()
	_fill(small, "u", 12)
	check(FreeLater.waiting() == 8, "8 distinct evicted meshes wait (%d)" % FreeLater.waiting())
	while FreeLater.waiting() > 0:
		FreeLater.step()
	check(small.size() == 4 and FreeLater.waiting() == 0, "drained, the 4 newest kept")
	FarMergeCache.max_count = 1024
	# hold_mesh with known bounds and hills: the node's box comes from the passed AABB, not the mesh's.
	var hills := [GroundHeight._watching, GroundHeight._lo, GroundHeight._hi]
	GroundHeight._watching = true
	GroundHeight._lo = -2.0
	GroundHeight._hi = 4.0
	var n := MeshInstance3D.new()
	n.mesh = _mesh()  # its own bounds: (-1,0,-2) .. (3,5,4)
	var known := AABB(Vector3(10, 0, 10), Vector3(2, 3, 2))
	GroundHeight.hold_mesh(n, known)
	check(n.custom_aabb == GroundHeight.grow(known), "hold_mesh with bounds and hills: box from the passed AABB (%s)" % n.custom_aabb)
	GroundHeight.hold_mesh(n)
	check(n.custom_aabb == GroundHeight.grow(n.mesh.get_aabb()), "hold_mesh without bounds: box from the mesh (%s)" % n.custom_aabb)
	n.free()
	GroundHeight._watching = hills[0]
	GroundHeight._lo = hills[1]
	GroundHeight._hi = hills[2]
	# Merge._finish sets aabb (on) and leaves it empty (off).
	for on in [true, false]:
		FarChunks.Merge.aabb_on = on
		var m := FarChunks.Merge.new()
		m.material = FarChunks.material()
		m.nature_material = FarChunks.nature_material()
		m.low_material = FarChunks.low_material()
		m.crown_material = FarChunks.crown_material()
		m._finish(PackedVector3Array([Vector3(-1, 0, -2), Vector3(3, 1, 0), Vector3(0, 5, 4)]),
			PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE]),
			PackedInt32Array([0, 1, 2]), PackedVector3Array(), PackedColorArray(), PackedInt32Array(),
			PackedVector3Array(), PackedColorArray(), PackedInt32Array(), PackedVector3Array(), PackedColorArray(),
			PackedVector2Array(), PackedInt32Array())
		check((m.aabb.size != Vector3.ZERO) == on, "Merge._finish aabb set only with --far-aabb-cache on (%s)" % m.aabb)
	FarChunks.Merge.aabb_on = true
	FarMergeCache.max_count = keep[0]
	FarMergeCache.max_bytes = keep[1]
	FarMergeCache.free_later_on = keep[2]
	FreeLater.on = keep[3]
	print("RESULT ", "PASS" if _fails == 0 else "FAIL %d" % _fails)
	quit(_fails)
