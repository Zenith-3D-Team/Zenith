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
	_test_wire_hover(world, wires)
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

	# Counts and piles shorter than the belt list: the belts past their end get 1, nothing is read beyond them.
	var long_l := PackedInt32Array()
	for i in 200:
		long_l.append_array([i * 256, 0, 4, 5, 6])
	var short_res: Array = wn.compose_chunk([long_l, PackedInt32Array([2, 3]), PackedInt32Array([2, 3])],
		{Vector2i(-1, -1): [-1, -1, 0, 0, 0, 0, 0, 1, 1]})
	var ph: PackedInt32Array = short_res[2]
	check(ph.size() == 400 and ph[0] == 2 and ph[1] == 3 and ph.slice(2).count(1) == 398, "WiresNative.compose_chunk: short piles are not read past their end")
	bl._raw[Vector2i(1, 0)] = [PackedInt32Array([10624, 2688, 4, 5, 6, 10880, 2688, 4, 5, 6]), PackedInt32Array([2, 2]), PackedInt32Array([2, 2])]
	bl._local.erase(Vector2i(1, 0))
	bl.take_snapshots(PackedInt64Array([23 * 8 + 1, 1, 10880, 2688, 8, 2, 1]))
	var short_entry: Array = bl._local[Vector2i(1, 0)][Vector2i(10880, 2688)]
	check(int(short_entry[8]) == 1, "WiresNative.take_snapshots: short piles are not read past their end (%s)" % [short_entry])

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


## The hovered entity's wires: its own, and one only the other end lists; the chunks' meshes stay as they are.
func _test_wire_hover(world: Node3D, wires: Node3D) -> void:
	world._add([70, 1, 5 * 256, 5 * 256, 0, {"w": [71, 72], "r": [71]}])
	world._add([71, 1, 9 * 256, 5 * 256, 0, {"w": [70], "r": [70]}])
	world._add([72, 1, 5 * 256, 9 * 256, 0, {"w": [70, 73]}])
	world._add([73, 1, 9 * 256, 9 * 256, 0, {"w": [72], "g": [70]}])
	wires._rebuild(Vector2i.ZERO)
	var spans: int = wires.span_count()
	var chunk_mesh: Mesh = wires._meshes[Vector2i.ZERO].mesh
	wires.highlight(null)
	check(wires.highlight_count() == 0 and wires._hover == null, "wire hover: nothing hovered, nothing made")
	wires.highlight(world.entities[72])
	check(wires.highlight_count() == 2, "wire hover: only the entity's own wires, not its network's (%d)" % wires.highlight_count())
	wires.highlight(world.entities[70])
	check(wires.highlight_count() == 4, "wire hover: two copper, a red, and the green one only the other end lists (%d)" % wires.highlight_count())
	var mesh: Mesh = wires._hover.mesh
	check(mesh != null and (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 4 * 39, "wire hover: a mesh of four wires")
	wires.highlight(world.entities[70])
	wires._on_entities_changed(Vector2i(3, 3))
	wires.highlight(world.entities[70])
	check(wires._hover.mesh == mesh, "wire hover: the same mesh while its wires stay the same")
	check(wires.span_count() == spans and wires._meshes[Vector2i.ZERO].mesh == chunk_mesh, "wire hover: the chunk's own mesh is not touched")
	world.entities[70].extra["w"] = [71]
	wires._on_entities_changed(Vector2i.ZERO)
	wires.highlight(world.entities[70])
	check(wires.highlight_count() == 3, "wire hover: a wire taken off the hovered pole goes at once (%d)" % wires.highlight_count())
	wires.highlight(null)
	check(wires.highlight_count() == 0 and wires._hover.mesh == null, "wire hover: moving off frees the mesh")
	WireLayer.wire_hover = false
	wires.highlight(world.entities[70])
	check(wires.highlight_count() == 0, "--wire-hover=off: no highlight")
	WireLayer.wire_hover = true


## A chunk of the test's world with these records in it.
func _wire_chunk(world: Node3D, c: Vector2i, records: Array) -> void:
	var cv: Node3D = ChunkView.new()
	cv.coord = c
	world.chunks[c] = cv
	world.add_child(cv)
	for rec: Array in records:
		world._add(rec)


## The first and last cross-section of each span in the chunk's mesh, as [start, end] middles.
func _span_ends(wires: Node3D, c: Vector2i) -> Array:
	var out := []
	var mi: MeshInstance3D = wires._meshes.get(c)
	if mi == null:
		return out
	var v: PackedVector3Array = mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	for i in range(0, v.size(), 39):  # 13 rings of 3
		out.append([(v[i] + v[i + 1] + v[i + 2]) / 3.0, (v[i + 36] + v[i + 37] + v[i + 38]) / 3.0])
	return out


## Wires on second connectors (extra.wn) and long wires whose other end isn't loaded (extra.wf).
func _test_wire_connectors() -> void:
	var world: Node3D = WorldMirror.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([
		[1, "small-electric-pole", "electric-pole", -0.25, -0.25, 0.25, 0.25, 120, 90, 60, 1, 1],
		[2, "decider-combinator", "decider-combinator", -0.5, -1.0, 0.5, 1.0, 120, 90, 60, 1, 2],
		[3, "power-switch", "power-switch", -1.0, -1.0, 1.0, 1.0, 120, 90, 60, 2, 2],
		[4, "big-electric-pole", "electric-pole", -1.0, -1.0, 1.0, 1.0, 120, 90, 60, 2, 2]])
	var wires: Node3D = WireLayer.new()
	wires.world = world
	root.add_child(wires)
	# A decider (facing east) wired to itself; a switch between two poles, one of them with the higher unit; two
	# deciders wired output to input both ways in one colour.
	_wire_chunk(world, Vector2i.ZERO, [
		[10, 2, 4 * 256, 4 * 256, 4, {"g": [10, 10], "wn": [10, 21]}],
		[20, 1, 10 * 256, 10 * 256, 0, {"w": [21]}],
		[21, 3, 14 * 256, 10 * 256, 0, {"w": [20, 22], "wn": [13]}],
		[22, 1, 18 * 256, 10 * 256, 0, {"w": [21]}],
		[30, 2, 4 * 256, 20 * 256, 0, {"r": [31, 31], "wn": [5, 18]}],
		[31, 2, 9 * 256, 20 * 256, 0, {"r": [30, 30], "wn": [6, 17]}]])
	wires._rebuild(Vector2i.ZERO)
	var spans := _span_ends(wires, Vector2i.ZERO)
	check(wires.span_count() == 5 and spans.size() == 5, "wires: one span a wire (%d)" % wires.span_count())
	if spans.size() == 5:
		check(spans[0][0].x < 3.7 and spans[0][1].x > 4.3, "wires: a combinator's wire to itself goes from its back to its front: %s" % [spans[0]])
		check(spans[1][0].x < 13.5 and spans[1][1].x < 10.5 and spans[2][0].x > 14.5 and spans[2][1].x > 17.5,
			"wires: each of a switch's wires on its own side: %s %s" % [spans[1], spans[2]])
		check(spans[3][0].z < 19.7 and spans[3][1].z > 20.3 and spans[4][0].z > 20.3 and spans[4][1].z < 19.7,
			"wires: output to input, both ways: %s %s" % [spans[3], spans[4]])
	var east: Object = world.entities[10]
	var north: Object = world.entities[30]
	for second: bool in [false, true]:
		check(wires.attach_point(east, "r", second).z < 4.0 and wires.attach_point(east, "g", second).z > 4.0
			and wires.attach_point(north, "r", second).x < 4.0 and wires.attach_point(north, "g", second).x > 4.0,
			"wires: red on the left of the way a combinator faces, green on the right (second %s)" % second)
	# The hovered entity's wires hang from the same connectors, whichever end knows them.
	wires.highlight(world.entities[10])
	check(wires.highlight_count() == 1 and wires._hover_spans[0][0].x < 3.7 and wires._hover_spans[1][0].x > 4.3,
		"wire hover: a combinator's wire to itself once, from its back to its front: %s" % [wires._hover_spans])
	wires.highlight(world.entities[20])
	check(wires.highlight_count() == 1 and wires._hover_spans[1][0].x < 13.5, "wire hover: a pole's wire to the switch's west side: %s" % [wires._hover_spans])
	wires.highlight(world.entities[22])
	check(wires.highlight_count() == 1 and wires._hover_spans[1][0].x > 14.5, "wire hover: and to its east side: %s" % [wires._hover_spans])
	wires.highlight(world.entities[31])
	check(wires.highlight_count() == 2 and wires._hover_spans[0][0].z > 20.3 and wires._hover_spans[1][0].z < 19.7
		and wires._hover_spans[0][1].z < 19.7 and wires._hover_spans[1][1].z > 20.3, "wire hover: both wires between two combinators: %s" % [wires._hover_spans])
	wires.highlight(null)
	WireLayer.connectors = false
	wires._rebuild(Vector2i.ZERO)
	spans = _span_ends(wires, Vector2i.ZERO)
	check(wires.span_count() == 6 and spans.size() == 6 and spans[0][0].is_equal_approx(spans[0][1]) and absf(spans[2][1].x - 14.0) < 0.05,
		"--wire-connectors=off: the wires and places as before (%d)" % wires.span_count())
	WireLayer.connectors = true

	# A big pole's wire two chunks on: drawn to where `wf` says while that chunk isn't there, once when it is.
	var a := Vector2i(4, 0)
	var b := Vector2i(6, 0)
	var build := func() -> void:
		for i in 8:
			for c: Vector2i in wires._dirty.keys():
				wires._dirty.erase(c)
				wires._rebuild(c)
	_wire_chunk(world, a, [[50, 4, 158 * 256, 10 * 256, 0, {"w": [40], "wf": [0, 36 * 256, 0, 4]}]])
	wires._on_entities_changed(a)
	build.call()
	spans = _span_ends(wires, a)
	check(spans.size() == 1 and absf(spans[0][1].x - 194.0) < 0.1, "wf: drawn to the pole that isn't loaded: %s" % [spans])
	check(wires._one_ended.is_empty(), "wire hover: a wire to a pole that isn't loaded is not one only its other end lists")
	wires.highlight(world.entities[50])
	check(wires.highlight_count() == 1 and absf(wires._hover_spans[1][0].x - 194.0) < 0.1, "wire hover: to the pole that isn't loaded: %s" % [wires._hover_spans])
	_wire_chunk(world, b, [[40, 4, 194 * 256, 10 * 256, 0, {"w": [50], "wf": [0, -36 * 256, 0, 4]}]])
	wires._on_entities_changed(b)
	build.call()
	check(_span_ends(wires, a).is_empty() and _span_ends(wires, b).size() == 1, "wf: drawn once when both are loaded")
	wires.highlight(world.entities[50])
	check(wires.highlight_count() == 1, "wire hover: once when both are loaded (%d)" % wires.highlight_count())
	wires.highlight(null)
	var gone: Node3D = world.chunks[b]
	world.chunks.erase(b)
	world.entities.erase(40)
	wires._on_entities_changed(b)
	build.call()
	check(_span_ends(wires, a).size() == 1 and _span_ends(wires, b).is_empty(), "wf: and again when that chunk goes")
	WireLayer.far_ends = false
	wires._rebuild(a)
	check(_span_ends(wires, a).is_empty(), "--wire-far-ends=off: not drawn, as before")
	WireLayer.far_ends = true
	gone.queue_free()
	wires.queue_free()
	world.queue_free()


## Wires end where the game's list has them on Factorio's pictures (ents cp, cp2; looks nw).
func _test_listed_points() -> void:
	var graphics: Script = load("res://scripts/world/mod_graphics.gd")
	var world: Node3D = WorldMirror.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([
		[1, "zz-tall-pole", "electric-pole", -0.5, -0.5, 0.5, 0.5, 120, 90, 60, 1, 1],
		[2, "zz-box", "container", -1.0, -1.0, 1.0, 1.0, 120, 90, 60, 2, 2],
		[3, "zz-belt", "transport-belt", -0.5, -0.5, 0.5, 0.5, 120, 90, 60, 1, 1],
		[4, "zz-decider", "decider-combinator", -0.5, -1.0, 0.5, 1.0, 120, 90, 60, 1, 2],
		[5, "zz-hidden", "container", -0.5, -0.5, 0.5, 0.5, 120, 90, 60, 1, 1],
		[6, "big-electric-pole", "electric-pole", -1.0, -1.0, 1.0, 1.0, 120, 90, 60, 2, 2],
		[7, "zz-recycler", "furnace", -1.0, -2.0, 1.0, 2.0, 120, 90, 60, 2, 4]])
	var wires: Node3D = WireLayer.new()
	wires.world = world
	root.add_child(wires)
	_wire_chunk(world, Vector2i.ZERO, [
		[10, 1, 4 * 256, 4 * 256, 0, {"r": [12]}], [11, 2, 8 * 256, 8 * 256, 0, {}], [12, 5, 9 * 256, 4 * 256, 0, {"r": [10]}],
		[13, 3, 12 * 256, 8 * 256, 4, {"s": "s"}], [14, 3, 13 * 256, 8 * 256, 0, {"s": "l"}], [15, 4, 16 * 256, 8 * 256, 4, {}],
		[16, 6, 20 * 256, 8 * 256, 0, {}], [17, 7, 24 * 256, 8 * 256, 4, {}], [18, 7, 28 * 256, 8 * 256, 4, {"mi": 1}]])
	var rec := func(unit: int) -> Object: return world.entities[unit]
	var before: Vector3 = wires.attach_point(rec.call(11), "r")
	wires._rebuild(Vector2i.ZERO)
	check(wires.span_count() == 1, "listed points: the pole's wire is drawn without a list")
	graphics.ents = {
		"zz-tall-pole": {"cp": [[0, -128, 32, -128, null, null], [64, 0, 64, 0, 64, 0]]},
		"zz-box": {"cp": [[16, 0, 16, 60]]},
		"zz-belt": {"cp": [[1, 0, 0, 0], [2, 0, 0, 0], [3, 0, 0, 0], [4, 0, 0, 0], [5, 0, 0, 0], [6, 0, 0, 0], [7, 0, 0, 0]]},
		"zz-decider": {"cp": [[0, 9, 0, 9], [-40, 0, -40, 0], [0, 0, 0, 0], [0, 0, 0, 0]],
			"cp2": [[0, 0, 0, 0], [40, 0, 40, 0], [0, 0, 0, 0], [0, 0, 0, 0]]},
		"zz-recycler": {"cp": [[0, 0, 0, 0], [32, 0, 32, 0], [0, 0, 0, 0], [0, 0, 0, 0]],
			"cpf": [[0, 0, 0, 0], [-16, 0, -16, 0], [0, 0, 0, 0], [0, 0, 0, 0]]},
		"big-electric-pole": {"cp": [[0, -246, 58, -211, -58, -211]]}}
	var pole: Vector3 = wires.attach_point(rec.call(10), "w")
	check(pole.is_equal_approx(Vector3(4.0, 2.0 / cos(deg_to_rad(48.0)), 4.0)) and is_equal_approx(wires.attach_point(rec.call(10), "r").x, 4.5),
		"a mod's pole: the picture's height is the wire's, its first picture's points: %s" % [pole])
	var top: Vector3 = wires.attach_point(rec.call(11), "r")
	var front: Vector3 = wires.attach_point(rec.call(11), "g")
	check(is_equal_approx(top.x, 8.25) and top.y > 0.5 and top.z > 8.0 and top.z < 9.0, "a point on the picture's roof is on the top: %s" % [top])
	check(is_equal_approx(front.z, 9.0) and front.y < 0.2 and front.y >= 0.0, "one low on it on the front side: %s" % [front])
	check(is_equal_approx(wires.attach_point(rec.call(13), "r").x, 12.0 + 2.0 / 64.0)
		and is_equal_approx(wires.attach_point(rec.call(14), "r").x, 13.0 + 7.0 / 64.0), "a belt by its shape: across, and west to north")
	check(wires.attach_point(rec.call(15), "g").x < 15.5 and wires.attach_point(rec.call(15), "g", true).x > 16.5, "a combinator's two sides by direction")
	var mirrored: Script = load("res://scripts/world/mirrored_models.gd")
	check(is_equal_approx(wires.attach_point(rec.call(17), "r").x, 24.5) and is_equal_approx(wires.attach_point(rec.call(18), "r").x, 27.75),
		"a flipped recycler has its connector where its flipped picture has it")
	var flips: bool = mirrored.enabled
	mirrored.enabled = false
	check(is_equal_approx(wires.attach_point(rec.call(18), "r").x, 28.5), "--flipped-buildings=old: where its model has it, drawn as any other")
	mirrored.enabled = flips
	var big: Vector3 = wires.attach_point(rec.call(16), "w")
	graphics.ents.erase("big-electric-pole")
	check(big == wires.attach_point(rec.call(16), "w"), "the base poles keep the points fitted to their models")
	graphics.looks = {"nw": {"zz-hidden": 2}}
	wires._rebuild(Vector2i.ZERO)
	check(wires.span_count() == 0 and not wires._meshes.has(Vector2i.ZERO), "no wire and no box at an entity whose prototype draws none")
	WireLayer.listed_points = false
	check(wires.attach_point(rec.call(11), "r") == before, "--wire-points=fixed: as before")
	WireLayer.listed_points = true
	graphics.clear()
	wires._dirty.clear()
	wires._process(0.0)
	check(wires._list == graphics.generation, "another list has the wires drawn again")
	wires.queue_free()
	world.queue_free()


## Whatever is wired shows its connector box where the wires end; poles, combinators and what has no wire don't.
func _test_connector_boxes() -> void:
	var nat: Object = ClassDB.instantiate(&"WiresNative")
	check(nat.has_method(&"build_connectors"), "connector boxes: the library builds them")
	if not nat.has_method(&"build_connectors"):
		return
	var made: Array = nat.call(&"build_connectors", PackedVector3Array([Vector3(3, 1, 2)]))
	var v: PackedVector3Array = made[Mesh.ARRAY_VERTEX]
	var n: PackedVector3Array = made[Mesh.ARRAY_NORMAL]
	var ix: PackedInt32Array = made[Mesh.ARRAY_INDEX]
	var outward := true
	for i in range(0, ix.size(), 3):
		outward = outward and (v[ix[i + 1]] - v[ix[i]]).cross(v[ix[i + 2]] - v[ix[i]]).dot(n[ix[i]]) < 0.0
	check(v.size() == 40 and ix.size() == 60 and outward, "a foot and a box of five sides each, their faces outward")
	var world: Node3D = WorldMirror.new()
	root.add_child(world)
	world.protos = ProtoDB.new()
	world.protos.add_entities([
		[1, "small-electric-pole", "electric-pole", -0.25, -0.25, 0.25, 0.25, 120, 90, 60, 1, 1],
		[2, "zz-box", "container", -0.5, -0.5, 0.5, 0.5, 120, 90, 60, 1, 1],
		[3, "constant-combinator", "constant-combinator", -0.5, -0.5, 0.5, 0.5, 120, 90, 60, 1, 1]])
	var wires: Node3D = WireLayer.new()
	wires.world = world
	root.add_child(wires)
	_wire_chunk(world, Vector2i.ZERO, [
		[10, 1, 4 * 256, 4 * 256, 0, {"r": [11], "g": [13]}], [11, 2, 8 * 256, 4 * 256, 0, {"r": [10]}],
		[12, 2, 12 * 256, 4 * 256, 0, {}], [13, 3, 16 * 256, 4 * 256, 0, {"g": [10]}]])
	wires._rebuild(Vector2i.ZERO)
	var mesh: ArrayMesh = wires._meshes[Vector2i.ZERO].mesh
	check(wires.span_count() == 2 and mesh.get_surface_count() == 2, "two wires, and the boxes beside them")
	if mesh.get_surface_count() == 2:
		var boxes: AABB = AABB()
		var pts: PackedVector3Array = mesh.surface_get_arrays(1)[Mesh.ARRAY_VERTEX]
		boxes.position = pts[0]
		for p in pts:
			boxes = boxes.expand(p)
		check(pts.size() == 40 and boxes.has_point(wires.attach_point(world.entities[11], "r").lerp(wires.attach_point(world.entities[11], "g"), 0.5)),
			"one box, on the wired chest: %s" % [boxes])
	WireLayer.connector_boxes = false
	wires._rebuild(Vector2i.ZERO)
	check((wires._meshes[Vector2i.ZERO].mesh as ArrayMesh).get_surface_count() == 1, "--circuit-connectors=off: the wires alone")
	WireLayer.connector_boxes = true
	wires.queue_free()
	world.queue_free()


func _initialize() -> void:
	NativeLibrary.ensure()
	WireLayer = load("res://scripts/world/wires.gd")
	BeltLanes = load("res://scripts/world/belt_lanes.gd")
	WorldMirror = load("res://scripts/world/world.gd")
	ChunkView = load("res://scripts/world/chunk_view.gd")
	_test_contact_shade()
	_test_cliff_wall()
	_test_wires_and_lanes()
	_test_wire_connectors()
	_test_listed_points()
	_test_connector_boxes()
	print("contact_cliff_wires_native_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)
