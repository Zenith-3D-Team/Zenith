extends SceneTree
## Native parity, correctness, and benchmarks for ContactShadeNative, CliffWallNative, and WiresNative.
##   godot --headless --audio-driver Dummy --path client -s res://tests/contact_cliff_wires_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ContactShade := preload("res://scripts/world/contact_shade.gd")
const Switches := preload("res://scripts/switches.gd")
const CliffWall := preload("res://scripts/world/cliff_wall.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

var WireLayer: Script
var BeltLanes: Script
var WorldMirror: Script
var ChunkView: Script

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _quad_group(list: Array) -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	var v := PackedVector3Array()
	var ix := PackedInt32Array()
	for q: Array in list:
		var b := v.size()
		var y := float(q[4])
		v.append_array([
			Vector3(q[0], y, q[1]),
			Vector3(q[2], y, q[1]),
			Vector3(q[0], y, q[3]),
			Vector3(q[2], y, q[3]),
		])
		ix.append_array([b, b + 1, b + 2, b + 1, b + 3, b + 2])
	a[Mesh.ARRAY_VERTEX] = v
	a[Mesh.ARRAY_INDEX] = ix
	return [[], a, 0]


func _mask_at(mask: Array, bytes: PackedByteArray, x: float, z: float) -> int:
	var r: Rect2 = mask[0]
	var i := clampi(floori((x - r.position.x) / r.size.x * ContactShade.MASK_SIZE), 0, ContactShade.MASK_SIZE - 1)
	var j := clampi(floori((z - r.position.y) / r.size.y * ContactShade.MASK_SIZE), 0, ContactShade.MASK_SIZE - 1)
	return bytes[j * ContactShade.MASK_SIZE + i]


func _test_contact_shade() -> void:
	var cs_nat: Object = ClassDB.instantiate(&"ContactShadeNative")
	check(cs_nat != null, "ContactShadeNative instantiates")

	# 1. feet_of: base box, floating, unused vertices, round foot, multi-leg.
	var box_grp := _quad_group([[-1.4, -1.3, 1.4, 1.3, 0.0]])
	var feet := ContactShade.feet_of([box_grp])
	check(feet.size() == 1 and (feet[0][0] as Rect2).is_equal_approx(Rect2(-1.4, -1.3, 2.8, 2.6)) and float(feet[0][1]) < 0.05,
		"ContactShade.feet_of: flat base box")
	check(ContactShade.feet_of([_quad_group([[-0.5, -0.5, 0.5, 0.5, 0.5]])]).is_empty(),
		"ContactShade.feet_of: floating model empty")
	var legs: Array = []
	for c: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(-1, 1), Vector2(1, 1)]:
		legs.append(_quad_group([[c.x - 0.1, c.y - 0.1, c.x + 0.1, c.y + 0.1, 0.0]]))
	var leg_feet := ContactShade.feet_of(legs)
	check(leg_feet.size() == 4, "ContactShade.feet_of: 4 legs stay 4 feet (%d)" % leg_feet.size())

	# 2. mask_of & _distances: L-shape cutout, elevated ledge, joined belt cut.
	var l_groups := [_quad_group([[-1, -1, 1, 0, 0.0], [-1, 0, 0, 1, 0.0], [-1, -1, 1, 1, 0.6]])]
	var l_mask := ContactShade.mask_of(l_groups)
	check(l_mask.size() == 3 and (l_mask[1] as PackedByteArray).size() == ContactShade.MASK_SIZE * ContactShade.MASK_SIZE,
		"ContactShade.mask_of: L-shape produces 64x64 SDF")
	if l_mask.size() == 3:
		var lb: PackedByteArray = l_mask[1]
		check(_mask_at(l_mask, lb, 0.5, -0.5) == 0 and _mask_at(l_mask, lb, -0.5, 0.5) == 0 and _mask_at(l_mask, lb, 0.6, 0.6) == 255,
			"ContactShade.mask_of: L-shape 0 on contact, 255 under overhanging roof corner")

	var belt := ContactShade.mask_of([_quad_group([[-0.42, -0.5, -0.36, 0.5, 0.0], [0.36, -0.5, 0.42, 0.5, 0.0], [-0.36, -0.5, 0.36, 0.5, 0.1]])])
	var bj: PackedByteArray = belt[2]
	check(not bj.is_empty() and _mask_at(belt, bj, 0.47, 0.56) == 255 and _mask_at(belt, bj, 0.47, -0.56) == 255
		and _mask_at(belt, bj, 0.47, 0.46) < 60,
		"ContactShade.mask_of: joined belt mask cut cleanly at half-tile ends")

	# Direct _distances test with cuts.
	var w_in := PackedFloat32Array()
	w_in.resize(16 * 16)
	w_in[8 * 16 + 8] = 1.0
	var d_plain := ContactShade._distances(w_in, 16, Vector2(0.1, 0.1), {})
	var d_cut := ContactShade._distances(w_in, 16, Vector2(0.1, 0.1), {1: 9.2})
	check(d_plain[8 * 16 + 8] == 0 and d_plain[8 * 16 + 10] < 255 and d_cut[8 * 16 + 10] == 255,
		"ContactShade._distances: SDF propagation and cut clipping")

	# 3. silo_mask_of & silo_feet_of: ring with pit walls inside hole_spec.z.
	var silo := ArrayMesh.new()
	var sv := PackedVector3Array()
	var si := PackedInt32Array()
	var n_seg := 32
	for k in n_seg:
		var a0 := float(k) / n_seg * TAU
		var a1 := float(k + 1) / n_seg * TAU
		# Outer ground collar r=3.0..4.5, y=0.0
		var b := sv.size()
		sv.append_array([
			Vector3(cos(a0) * 3.0, 0.0, sin(a0) * 3.0),
			Vector3(cos(a0) * 4.5, 0.0, sin(a0) * 4.5),
			Vector3(cos(a1) * 3.0, 0.0, sin(a1) * 3.0),
			Vector3(cos(a1) * 4.5, 0.0, sin(a1) * 4.5),
		])
		si.append_array([b, b + 1, b + 2, b + 1, b + 3, b + 2])
		# Pit wall inside hole r=1.5, y=0.0..-1.0 (must be excluded by hole cutout)
		var bp := sv.size()
		sv.append_array([
			Vector3(cos(a0) * 1.5, 0.0, sin(a0) * 1.5),
			Vector3(cos(a1) * 1.5, 0.0, sin(a1) * 1.5),
			Vector3(cos(a0) * 1.5, -0.02, sin(a0) * 1.5),
		])
		si.append_array([bp, bp + 1, bp + 2])
	var sa := []
	sa.resize(Mesh.ARRAY_MAX)
	sa[Mesh.ARRAY_VERTEX] = sv
	sa[Mesh.ARRAY_INDEX] = si
	silo.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sa)
	var hole := Vector3(0.0, 0.0, 2.5)
	var smask := ContactShade.silo_mask_of(silo, hole)
	check(smask.size() == 3 and _mask_at(smask, smask[1], 0.0, 0.0) == 255 and _mask_at(smask, smask[1], 3.7, 0.0) == 0,
		"ContactShade.silo_mask_of: hole centre cleared to 255, outer collar 0")
	var sfeet := ContactShade.silo_feet_of(silo, hole)
	check(sfeet.size() == 1 and (sfeet[0][0] as Rect2).size.x > 8.5 and float(sfeet[0][1]) > 4.0,
		"ContactShade.silo_feet_of: outer collar bounds and round corner radius")

	# 4. joined & prepare: MultiMesh packing & neighbour halving.
	var belt_box := ArrayMesh.new()
	belt_box.set_meta(ContactShade.META, [[Rect2(-0.42, -0.5, 0.84, 1.0), 0.02]])
	var mesh_box := ArrayMesh.new()
	mesh_box.set_meta(ContactShade.META, [[Rect2(-0.5, -0.5, 1.0, 1.0), 0.05]])
	var rings: Array = []
	for i in 4:
		ContactShade.collect(rings, "transport-belt", "transport-belt", belt_box, Transform3D(Basis.IDENTITY, Vector3(0.5, 0, 0.5 + i)), Vector2.ZERO, Vector2.ZERO)
	ContactShade.collect(rings, "assembling-machine-1", "assembling-machine", mesh_box, Transform3D(Basis.IDENTITY, Vector3(10.5, 0, 10.5)), Vector2.ZERO, Vector2.ZERO)
	ContactShade.collect(rings, "assembling-machine-1", "assembling-machine", mesh_box, Transform3D(Basis.IDENTITY, Vector3(11.7, 0, 10.5)), Vector2.ZERO, Vector2.ZERO)
	var prep := ContactShade.prepare(rings, ContactShade.REACH)
	check(not prep.empty and prep.box_count == 3 and prep.box_buf.size() == 3 * 20,
		"ContactShade.prepare: 4 joined belts + 2 machines -> 3 packed boxes (got %d)" % prep.box_count)
	# Neighbours at 10.5 and 11.7 (gap 0.2 < 0.54) halve facing sides (east on first -> r < 0.8, west on second -> g < 0.8).
	# Joined belts are appended after unjoined boxes, so machines are instances 0 and 1.
	check(prep.box_buf[12] < 0.8 and prep.box_buf[20 + 13] < 0.8,
		"ContactShade.prepare: facing sides weakened in packed MultiMesh color")

	# 5. Nature & world-prop contact shadows (--contact-shade-nature=on|off) + trunk clamping.
	check(Switches.REGISTRY.has("--contact-shade-nature") and Switches.is_known("--contact-shade-nature"),
		"ContactShade: --contact-shade-nature registered in Switches")
	var was_nature := ContactShade.nature_enabled
	Switches.set_test_args(PackedStringArray(["--contact-shade-nature=on"]))
	check(ContactShade.refresh_nature_switch(), "ContactShade: --contact-shade-nature=on enables nature_enabled")
	for pair: Array in [
		["tree-01", "tree"], ["yumako-tree", "plant"], ["big-rock", "simple-entity"],
		["cliff", "cliff"], ["rail-support", "rail-support"], ["biter-spawner", "unit-spawner"],
	]:
		var st: Array = ContactShade.style_for(str(pair[0]), str(pair[1]))
		check(st.size() >= 2 and float(st[0]) > 0.0 and float(st[0]) <= 1.0,
			"ContactShade: nature=on gives style for %s (%s): %s" % [pair[0], pair[1], st])
	for excl: Array in [
		["iron-ore", "resource"], ["fish", "fish"], ["biter-corpse", "corpse"],
		["land-mine", "land-mine"], ["straight-rail", "straight-rail"], ["rail-ramp", "rail-ramp"],
	]:
		check(ContactShade.style_for(str(excl[0]), str(excl[1])).is_empty(),
			"ContactShade: flat/moving %s (%s) stays excluded" % [excl[0], excl[1]])
	check(ContactShade.mask_wanted("big-rock") and ContactShade.mask_wanted("cliff-sides")
		and ContactShade.mask_wanted("rail-support") and ContactShade.mask_wanted("rail-signal"),
		"ContactShade.mask_wanted: allows rocks, cliffs, rail-support when nature=on")
	check(not ContactShade.mask_wanted("tree-01") and not ContactShade.mask_wanted("big-rock-corpse")
		and not ContactShade.mask_wanted("straight-rail") and not ContactShade.mask_wanted("iron-ore"),
		"ContactShade.mask_wanted: rejects trees, rock corpses, rails, and ores")

	# Trunk footprint clamping: giant canopy box / wide root feet / 3x scaled rotated transform stay trunk-tight & circular.
	var big_canopy_tree := ArrayMesh.new()
	big_canopy_tree.set_meta(ContactShade.META, [
		[Rect2(-2.5, -2.5, 5.0, 5.0), 0.1],
		[Rect2(2.2, 2.2, 0.4, 0.4), 0.05],
	])
	var trunk_rings: Array = []
	var big_xf := Transform3D(Basis(Vector3.UP, 0.7) * Basis.from_scale(Vector3(3.0, 3.0, 3.0)), Vector3(12.0, 0.0, -5.0))
	ContactShade.collect(trunk_rings, "tree-09", "tree", big_canopy_tree, big_xf, Vector2(-3.0, -3.0), Vector2(3.0, 3.0))
	ContactShade.collect(trunk_rings, "yumako-tree", "plant", null, big_xf, Vector2(-2.4, -2.4), Vector2(2.4, 2.4))
	check(trunk_rings.size() == 2, "ContactShade: tree and plant each emit 1 clamped trunk ring (%d)" % trunk_rings.size())
	for tr: Array in trunk_rings:
		var hx := float(tr[2])
		var hz := float(tr[3])
		var cr := float(tr[6])
		check(is_equal_approx(hx, hz) and is_equal_approx(cr, hx)
			and hx >= ContactShade.TRUNK_MIN_RADIUS - 1e-4 and hx <= ContactShade.TRUNK_WORLD_MAX_RADIUS + 1e-4,
			"ContactShade: trunk ring is circular & clamped to <= %.2f (got hx=%.3f hz=%.3f cr=%.3f)" % [
				ContactShade.TRUNK_WORLD_MAX_RADIUS, hx, hz, cr])

	# Rock mask + box collection & tree_template parity.
	var rock_mesh := ArrayMesh.new()
	var rock_mask := ContactShade.mask_of([_quad_group([[-0.7, -0.5, 0.7, 0.5, 0.0]])])
	rock_mesh.set_meta(ContactShade.MASK_META, ContactShade.commit_mask(rock_mask))
	var rock_xf := Transform3D(Basis(Vector3.UP, 0.5) * Basis.from_scale(Vector3(1.1, 1.0, 1.1)), Vector3(4.0, 0.0, 8.0))
	var rock_rings: Array = []
	ContactShade.collect(rock_rings, "big-rock", "simple-entity", rock_mesh, rock_xf, Vector2(-0.8, -0.8), Vector2(0.8, 0.8))
	check(rock_rings.size() == 1 and (rock_rings[0] as Array).size() == 11,
		"ContactShade: big-rock uses rotated contact mask when available")
	var tree_tpl := ContactShade.tree_template("tree-09", "tree", big_canopy_tree, Vector2(-3.0, -3.0), Vector2(3.0, 3.0))
	var rock_tpl := ContactShade.tree_template("big-rock", "simple-entity", rock_mesh, Vector2(-0.8, -0.8), Vector2(0.8, 0.8))
	check(tree_tpl.size() == 6 and int(tree_tpl[0]) == 1 and rock_tpl.size() == 6 and int(rock_tpl[0]) == 2,
		"ContactShade.tree_template: emits mode 1 for trees and mode 2 for masked rocks")

	# --contact-shade-nature=off restores previous empty [] behavior.
	Switches.set_test_args(PackedStringArray(["--contact-shade-nature=off"]))
	check(not ContactShade.refresh_nature_switch(), "ContactShade: --contact-shade-nature=off disables nature_enabled")
	for pair: Array in [
		["tree-01", "tree"], ["yumako-tree", "plant"], ["big-rock", "simple-entity"],
		["cliff", "cliff"], ["rail-support", "rail-support"], ["biter-spawner", "unit-spawner"],
	]:
		check(ContactShade.style_for(str(pair[0]), str(pair[1])).is_empty(),
			"ContactShade: nature=off returns [] for %s (%s)" % [pair[0], pair[1]])
	check(not ContactShade.mask_wanted("big-rock") and not ContactShade.mask_wanted("cliff-sides")
		and not ContactShade.mask_wanted("rail-support") and ContactShade.mask_wanted("rail-signal"),
		"ContactShade.mask_wanted: nature=off restores previous rock/cliff/rail-support exclusions")
	var off_rings: Array = []
	ContactShade.collect(off_rings, "tree-01", "tree", big_canopy_tree, big_xf, Vector2(-1, -1), Vector2(1, 1))
	ContactShade.collect(off_rings, "big-rock", "simple-entity", rock_mesh, rock_xf, Vector2(-1, -1), Vector2(1, 1))
	check(off_rings.is_empty(), "ContactShade.collect: nature=off emits no rings for trees or rocks")
	Switches.reset_cache()
	ContactShade.nature_enabled = was_nature

	# Benchmark ContactShadeNative.
	var t0 := Time.get_ticks_usec()
	for _k in 50:
		ContactShade.mask_of(l_groups)
	var dt_mask := Time.get_ticks_usec() - t0
	var bench_rings: Array = []
	for i in 200:
		ContactShade.collect(bench_rings, "assembling-machine-1", "assembling-machine", mesh_box, Transform3D(Basis.IDENTITY, Vector3(i * 1.5, 0, 0.5)), Vector2.ZERO, Vector2.ZERO)
	t0 = Time.get_ticks_usec()
	for _k in 50:
		ContactShade.prepare(bench_rings, ContactShade.REACH)
	var dt_prep := Time.get_ticks_usec() - t0
	print("BENCH ContactShadeNative: 50x mask_of = %.2f ms, 50x prepare(200) = %.2f ms" % [dt_mask / 1000.0, dt_prep / 1000.0])


func _test_cliff_wall() -> void:
	var cw_nat: Object = ClassDB.instantiate(&"CliffWallNative")
	check(cw_nat != null, "CliffWallNative instantiates")

	var cells: Array = [
		CliffWall.cell(Vector2(2.0, 2.5), Vector2i(512, 640), "west-to-east"),
		CliffWall.cell(Vector2(6.0, 2.5), Vector2i(1536, 640), "west-to-north"),
		CliffWall.cell(Vector2(6.0, -1.5), Vector2i(1536, -384), "south-to-north"),
		CliffWall.cell(Vector2(-2.0, 2.5), Vector2i(-512, 640), "none-to-east"),
	]
	var job := CliffWall.Job.new()
	job.cells = cells
	CliffWall.run_job(job)
	check(job.arrays.size() == CliffWall.LEVELS and job.triangles > 0, "CliffWall.run_job: 3 LOD arrays built (%d tris)" % job.triangles)
	for lvl in CliffWall.LEVELS:
		var a: Array = job.arrays[lvl]
		check(a.size() == Mesh.ARRAY_MAX and (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() > 0,
			"CliffWall LOD %d valid Mesh arrays" % lvl)
	var t0: int = (job.arrays[0][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	var t1: int = (job.arrays[1][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	var t2: int = (job.arrays[2][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	check(t0 > t1 and t1 > t2 and t2 > 0, "CliffWall LODs get coarser (%d > %d > %d)" % [t0, t1, t2])

	# Weld check: straight run (2, 2.5) and corner (6, 2.5) share edge x=4.0 identically.
	var b0 := CliffWall.Builder.new()
	var b1 := CliffWall.Builder.new()
	CliffWall.build_cell(b0, cells[0], 0)
	CliffWall.build_cell(b1, cells[1], 0)
	var e0 := {}
	var e1 := {}
	for v in b0.verts:
		if absf(v.x - 4.0) < 1e-4:
			e0[Vector3i(roundi(v.x * 1000), roundi(v.y * 1000), roundi(v.z * 1000))] = true
	for v in b1.verts:
		if absf(v.x - 4.0) < 1e-4:
			e1[Vector3i(roundi(v.x * 1000), roundi(v.y * 1000), roundi(v.z * 1000))] = true
	check(e0.size() >= CliffWall.PROFILE.size() and e0 == e1, "CliffWallNative edge weld exact (%d verts)" % e0.size())

	# Benchmark CliffWallNative: 50 cells across 3 LODs.
	var bench_cells: Array = []
	for i in 50:
		bench_cells.append(CliffWall.cell(Vector2(2.0 + i * 4.0, 2.5), Vector2i((2 + i * 4) * 256, 640), "west-to-east"))
	var bj := CliffWall.Job.new()
	bj.cells = bench_cells
	var ts := Time.get_ticks_usec()
	CliffWall.run_job(bj)
	print("BENCH CliffWallNative: 50 cells (3 LODs, %d L0 tris) = %.2f ms" % [bj.triangles, (Time.get_ticks_usec() - ts) / 1000.0])


func _test_wires_and_lanes() -> void:
	var wn: Object = ClassDB.instantiate(&"WiresNative")
	check(wn != null, "WiresNative instantiates")

	# 1. Catenary wire mesh generation.
	var starts := PackedVector3Array([Vector3(0, 4, 0), Vector3(0, 4, 0), Vector3(0, 4, 0)])
	var ends := PackedVector3Array([Vector3(10, 4, 0), Vector3(0, 4, 10), Vector3(10, 4, 10)])
	var kinds := PackedInt32Array([0, 1, 2])
	var w_arr: Array = wn.call(&"build_wires", starts, ends, kinds)
	var wv: PackedVector3Array = w_arr[Mesh.ARRAY_VERTEX]
	var wi: PackedInt32Array = w_arr[Mesh.ARRAY_INDEX]
	var wc: PackedColorArray = w_arr[Mesh.ARRAY_COLOR]
	check(wv.size() == 3 * 13 * 3 and wi.size() == 3 * 12 * 18,
		"WiresNative.build_wires: exact vertex (%d) and index (%d) counts" % [wv.size(), wi.size()])
	# Midpoint sag of span 0 (10 tiles): 4.0 - 10.0 * 0.045 = 3.55.
	var mid_y := (wv[6 * 3].y + wv[6 * 3 + 1].y + wv[6 * 3 + 2].y) / 3.0
	check(absf(mid_y - 3.55) < 0.02, "WiresNative.build_wires: midpoint sag %.3f == 3.55" % mid_y)
	check(wc[0].is_equal_approx(WireLayer.COLORS["w"]) and wc[39].is_equal_approx(WireLayer.COLORS["r"]) and wc[78].is_equal_approx(WireLayer.COLORS["g"]),
		"WiresNative.build_wires: copper/red/green vertex colors")
	check((wn.call(&"build_wires", PackedVector3Array(), PackedVector3Array(), PackedInt32Array()) as Array).is_empty(),
		"WiresNative.build_wires: empty input returns empty array")

	# Wires node integration with WorldMirror.
	var world: Node3D = WorldMirror.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([[1, "small-electric-pole", "electric-pole", -0.25, -0.25, 0.25, 0.25, 120, 90, 60, 1, 1]])
	var cv: Node3D = ChunkView.new()
	cv.coord = Vector2i.ZERO
	world.chunks[Vector2i.ZERO] = cv
	world.add_child(cv)
	world._add([10, 1, 2 * 256 + 128, 2 * 256 + 128, 0, {"w": [11], "r": [11]}])
	world._add([11, 1, 8 * 256 + 128, 2 * 256 + 128, 0, {"w": [10]}])
	var wires: Node3D = WireLayer.new()
	wires.world = world
	root.add_child(wires)
	wires._rebuild(Vector2i.ZERO)
	check(wires.span_count() == 2 and wires._meshes.has(Vector2i.ZERO),
		"Wires._rebuild: deduplicates bidirectional wire and builds chunk mesh (%d spans)" % wires.span_count())
	wires.queue_free()
	world.queue_free()

	# 2. BeltLanes Job.build / Job.belt_tiles / Job.run (build_batch).
	var was_yaw := ItemCards.max_yaw
	ItemCards.max_yaw = 0.35
	var dense: Dictionary = BeltLanes.Job.build([100 * 256, 40 * 256, 4, 1, 2, 101 * 256, 40 * 256, 4, 0, 2], [4, 4, 0, 2], 0.2)
	var dbuf: PackedFloat32Array = dense.get(1, PackedFloat32Array())
	check(BeltLanes.Job.icon_count(dense) == 10 and dbuf.size() == 4 * 16 and is_equal_approx(dbuf[3], 99.625) and is_equal_approx(dbuf[12], 100.0),
		"BeltLanes.Job.build: dense lane packing & custom center")
	var piled: Dictionary = BeltLanes.Job.build([100 * 256, 40 * 256, 4, 1, 2], [2, 1], 0.2, [4, 1])
	var pbuf: PackedFloat32Array = piled.get(1, PackedFloat32Array())
	var seed0: int = BeltLanes.Job.slot_seed(100 * 256, 40 * 256, 0, 0)
	var want_a := ItemCards.turn_for(seed0, 2)
	check(BeltLanes.Job.icon_count(piled) == 9 and absf(pbuf[2 * 16] - cos(want_a)) < 0.0001 and absf(pbuf[2 * 16 + 2] - sin(want_a)) < 0.0001,
		"BeltLanes.Job.build: piled item turn_for parity")
	# Curved belt & variants.
	var curves := {Vector2i(100 * 256, 40 * 256): 1}
	var curved: Dictionary = BeltLanes.Job.build([100 * 256, 40 * 256, 4, 1, 0], [2, 0], 0.2, [], {1: 0.1}, curves, {1: 3}, 0.2)
	check(BeltLanes.Job.icon_count(curved) == 2, "BeltLanes.Job.build: curve + variants builds %d icons" % BeltLanes.Job.icon_count(curved))
	var tiles: PackedInt64Array = BeltLanes.Job.belt_tiles([101 * 256, 40 * 256, 4, 1, 0, 100 * 256, 40 * 256, 4, 0, 0, 99 * 256, 40 * 256, 4, 0, 2])
	check(tiles.size() == 2 and tiles[0] < tiles[1], "BeltLanes.Job.belt_tiles: sorted non-empty tile keys")

	var batch_job: RefCounted = BeltLanes.Job.new()
	batch_job.max_yaw = ItemCards.max_yaw
	batch_job.msgs = [[Vector2i(3, 1), PackedInt32Array([100 * 256, 40 * 256, 4, 1, 2]), PackedInt32Array([2, 3]), PackedInt32Array(), false]]
	batch_job.run()
	check(batch_job.results.size() == 1 and BeltLanes.Job.icon_count(batch_job.results[0][1]) == 5,
		"BeltLanes.Job.run (build_batch): builds batch result")

	# 3. BeltLanes snapshot composition (take_snapshots + compose_chunk).
	var sw: Node3D = WorldMirror.new()
	root.add_child(sw)
	sw.protos = ProtoDB.new()
	sw.protos.add_entities([[1, "transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 200, 180, 0, 1, 1]])
	var scv: Node3D = ChunkView.new()
	scv.coord = Vector2i(1, 0)
	sw.chunks[Vector2i(1, 0)] = scv
	sw.add_child(scv)
	# Belt at tile (41, 10) -> fixed (41*256+128, 10*256+128) = (10624, 2688), chunk (1, 0)
	sw._add([22, 1, 10624, 2688, 4, {}])
	sw._add([23, 1, 10880, 2688, 4, {}])
	var bl: Node3D = BeltLanes.new()
	bl.world = sw
	bl.protos = sw.protos
	bl.sync = true
	root.add_child(bl)
	bl.handle({"t": "bfar", "cx": 1, "cy": 0, "l": [10880, 2688, 4, 5, 6], "c": [1, 1]})
	# Splitter two lines to same slot: non-empty must win over empty; unknown (-1) asks.
	bl.take_snapshots(PackedInt64Array([
		22 * 8 + 5, 6, 10624, 2688, 7, 3, 2,
		22 * 8 + 7, 6, 10624, 2688, 0, 0, 1,
		22 * 8 + 2, 1, 10624, 2688, 8, 2, 1,
		999 * 8 + 1, 1, 10624, 2688, -1, 0, 1,
	]))
	check(bl._ask.has(Vector2i(1, 0)), "BeltLanes.take_snapshots: unknown (-1) marks chunk in _ask")
	var latest: Array = bl._latest.get(Vector2i(1, 0), [])
	check(latest.size() == 3 and (latest[0] as PackedInt32Array).size() == 10 and (latest[2] as PackedInt32Array).size() == 4,
		"BeltLanes.take_snapshots: composed raw + local with pile heights")
	var loc_entry: Array = bl._local[Vector2i(1, 0)][Vector2i(10624, 2688)]
	check(int(loc_entry[3]) == 7 and int(loc_entry[4]) == 8 and int(loc_entry[5]) == 3 and int(loc_entry[7]) == 2,
		"BeltLanes.take_snapshots: splitter empty line did not overwrite item 7")

	bl.queue_free()
	sw.queue_free()

	# Benchmarks for WiresNative.
	var bs := PackedVector3Array()
	var be := PackedVector3Array()
	var bk := PackedInt32Array()
	for i in 500:
		bs.append(Vector3(i * 2.0, 4.0, 0.0))
		be.append(Vector3(i * 2.0 + 7.5, 4.0, 3.0))
		bk.append(i % 3)
	var ts := Time.get_ticks_usec()
	wn.call(&"build_wires", bs, be, bk)
	var dt_wires := Time.get_ticks_usec() - ts

	var bl_l := PackedInt32Array()
	var bl_c := PackedInt32Array()
	for i in 1000:
		bl_l.append_array([(i % 32) * 256 + 128, (i / 32) * 256 + 128, 4, 1, 2])
		bl_c.append_array([4, 4])
	ts = Time.get_ticks_usec()
	BeltLanes.Job.build(bl_l, bl_c, 0.2)
	var dt_lanes := Time.get_ticks_usec() - ts

	# Snapshot benchmark: 1000 snapshots across 4 chunks.
	var bw: Node3D = WorldMirror.new()
	root.add_child(bw)
	bw.protos = ProtoDB.new()
	bw.protos.add_entities([[1, "transport-belt", "transport-belt", -0.4, -0.4, 0.4, 0.4, 200, 180, 0, 1, 1]])
	var bcv: Node3D = ChunkView.new()
	bcv.coord = Vector2i.ZERO
	bw.chunks[Vector2i.ZERO] = bcv
	bw.add_child(bcv)
	var snap_arr := PackedInt64Array()
	for i in 500:
		var u := 1000 + i
		var fx := (i % 32) * 256 + 128
		var fy := (i / 32) * 256 + 128
		bw._add([u, 1, fx, fy, 4, {}])
		snap_arr.append_array([u * 8 + 1, 1, fx, fy, 1, 2, 1, u * 8 + 2, 1, fx, fy, 2, 3, 1])
	var bbl: Node3D = BeltLanes.new()
	bbl.world = bw
	bbl.protos = bw.protos
	bbl.sync = false
	root.add_child(bbl)
	ts = Time.get_ticks_usec()
	bbl.take_snapshots(snap_arr)
	var dt_snap := Time.get_ticks_usec() - ts
	bbl.queue_free()
	bw.queue_free()

	ItemCards.max_yaw = was_yaw
	print("BENCH WiresNative: 500 spans = %.2f ms, 1000 belts build_lanes = %.2f ms, 1000 snap take_snapshots = %.2f ms" % [
		dt_wires / 1000.0, dt_lanes / 1000.0, dt_snap / 1000.0])


func _initialize() -> void:
	NativeLibrary.ensure()
	WireLayer = load("res://scripts/world/wires.gd")
	BeltLanes = load("res://scripts/world/belt_lanes.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ChunkView = load("res://scripts/world/chunk_view.gd")
	_test_contact_shade()
	_test_cliff_wall()
	_test_wires_and_lanes()
	print("contact_cliff_wires_native_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)
