extends SceneTree
## perf audit S5a, --mm-lod-buf: the static MultiMeshes of models with levels of detail are filled from a packed buffer
## (use_buf), a level swap sends the kept buffer again and never reads it back; --mm-lod-buf=off fills them instance by
## instance as before (pack_lod_buf: only the buffer kept).
##   godot --headless --audio-driver Dummy --path client -s res://tests/mm_lod_buf_test.gd

const ChunkView := preload("res://scripts/world/chunk_view.gd")
const Probing := preload("res://scripts/debug/probing.gd")

var passes := 0
var fails := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passes += 1
	else:
		fails += 1
		print("FAIL: %s" % msg)


func _initialize() -> void:
	var probing_was := Probing.on
	var mode_was := ChunkView.mm_lod_buf
	Probing.on = true
	_test_modes()
	for mode: bool in [true, false]:
		ChunkView.mm_lod_buf = mode
		_test_apply_and_swap(mode)
	ChunkView.mm_lod_buf = mode_was
	Probing.on = probing_was
	print("mm_lod_buf_test: %d passed, %d failed" % [passes, fails])
	quit(1 if fails > 0 else 0)


func _count(key: String) -> int:
	return int(ChunkView.counters.get(key, 0))


func _array_mesh(size: float) -> ArrayMesh:
	var box := BoxMesh.new()
	box.size = Vector3.ONE * size
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, box.get_mesh_arrays())
	return am


func _xforms(n: int) -> Array:
	var out: Array = []
	for i in n:
		out.append(Transform3D(Basis(Vector3.UP, 0.3 * i), Vector3(i, 0.0, -2.0 * i)))
	return out


## Which wants take the buffer path under each setting.
func _test_modes() -> void:
	var was := ChunkView.mm_lod_buf
	var lod := ChunkView.Want.new()
	lod.mesh = _array_mesh(1.0)
	lod.key = lod.mesh
	var plain := ChunkView.Want.new()
	plain.mesh = _array_mesh(1.0)
	plain.key = "box"  # (a card, box or cone: no levels)
	var grouped := ChunkView.Want.new()
	grouped.mesh = lod.mesh
	grouped.key = lod.mesh
	grouped.group = true
	var switched := ChunkView.Want.new()
	switched.mesh = lod.mesh
	switched.key = lod.mesh
	switched.switches = [[0, 1]]
	check(ChunkView._want_has_lods(lod) and not ChunkView._want_has_lods(plain), "a mesh key has levels, a card/box key has none")
	ChunkView.mm_lod_buf = true
	for w: ChunkView.Want in [lod, plain, grouped, switched]:
		ChunkView._buf_mode(w, ChunkView._want_has_lods(w))
	check(lod.use_buf and not lod.pack_lod_buf, "on: a model with levels is filled from its buffer")
	check(plain.use_buf and not plain.pack_lod_buf, "on: a model without levels as before")
	check(not grouped.use_buf and not grouped.pack_lod_buf, "on: a moving group is still filled per instance")
	check(not switched.use_buf and not switched.pack_lod_buf, "on: switchable belts are still filled per instance")
	ChunkView.mm_lod_buf = false
	for w: ChunkView.Want in [lod, plain, grouped, switched]:
		ChunkView._buf_mode(w, ChunkView._want_has_lods(w))
	check(not lod.use_buf and lod.pack_lod_buf, "off: a model with levels per instance, its buffer only kept (as before)")
	check(plain.use_buf and not plain.pack_lod_buf, "off: a model without levels as before")
	ChunkView.mm_lod_buf = was


## A chunk applying a model with levels, then the camera moving a level: the buffer path re-sends, the old path touches.
func _test_apply_and_swap(mode: bool) -> void:
	var cv: ChunkView = ChunkView.new()
	cv.coord = Vector2i.ZERO
	cv.lod_snap = true  # no cross-fade copy: only the swap itself
	root.add_child(cv)
	var model := _array_mesh(1.0)
	var coarse := _array_mesh(1.1)
	var w := ChunkView.Want.new()
	w.key = model
	w.mesh = model
	w.xforms = _xforms(5)
	ChunkView._buf_mode(w, true)
	w.stride = 12
	w.custom_off = 12
	if w.use_buf:
		w.buf = ChunkView.ChunkPrepJob.pack_buffer(w.xforms, [], false, false)
	elif w.pack_lod_buf:
		w.buf = ChunkView.ChunkPrepJob.pack_buffer(w.xforms, [], false, false)
	w.mesh_box = model.get_aabb()
	w.body_bounds = ChunkView.ChunkPrepJob.box_bounds(w.mesh_box, w.xforms)
	w.bounds_done = true
	ChunkView.counters.clear()
	cv._apply_prepared(w, {}, null, null)
	var mmi: MultiMeshInstance3D = cv._nodes.get(w.key)
	check(mmi != null and mmi.multimesh.instance_count == 5, "applied: 5 instances")
	if mmi == null:
		cv.free()
		return
	var st: ChunkView.LodState = cv._lods.get(mmi)
	check(st != null and st.buffer.size() == 5 * 12, "the state keeps the packed buffer (%d floats)" % (st.buffer.size() if st != null else -1))
	check(ChunkView._filled_by_buffer(mmi.multimesh) == mode, "filled %s" % ("from the buffer" if mode else "instance by instance"))
	ChunkView.counters.clear()
	cv._switch_level(mmi, st, 1, [[coarse, 0.1]])
	var mm := mmi.multimesh
	var swapped: bool = st.level == 1 and mm.mesh == coarse and mm.instance_count == 5
	if mode:
		check(swapped and _count("mm_buf_resends") == 1 and _count("mm_buf_mesh_readbacks") == 0 and _count("mm_buf_instance_writes") == 0
			and _count("lod_mesh_touches") == 0, "on: the level swap sends the kept buffer again (no read-back, no touch)")
	else:
		check(swapped and _count("mm_buf_resends") == 0 and _count("mm_buf_mesh_readbacks") == 0
			and _count("lod_mesh_touches") == (1 if ChunkView.lod_mesh_touch else 0), "off: the level swap touches an instance as before")
	# And back, then a rebuild of the chunk (its models in the same level): the same mesh, never a read-back.
	ChunkView.counters.clear()
	cv._switch_level(mmi, st, 0, [[coarse, 0.1]])
	check(mm.mesh == model and _count("mm_buf_mesh_readbacks") == 0, "back to the whole model: no read-back (%s)" % ("on" if mode else "off"))
	ChunkView.counters.clear()
	w.xforms = _xforms(5)
	w.buf = ChunkView.ChunkPrepJob.pack_buffer(w.xforms, [], false, false)
	cv._apply_prepared(w, {}, null, null)
	check(mm.mesh == model and mm.instance_count == 5 and _count("mm_buf_mesh_readbacks") == 0 and _count("mm_buf_instance_writes") == 0,
		"a rebuild at the same level reads nothing back and writes nothing on the buffer (%s)" % ("on" if mode else "off"))
	cv.free()
