extends SceneTree
## Unit tests, parity checks, watertightness verification, and benchmarks for ModelLodNative and
## CreatureMeshSliceNative (plus ModelLods and AddonCreatures integration).
##   godot --headless --audio-driver Dummy --path client -s res://tests/model_lod_slice_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const TestEnv := preload("res://tests/test_env.gd")

var fails := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)
	else:
		print("  ok: ", what)


func _init() -> void:
	TestEnv.isolate("model-lod-slice-native-test")
	if not NativeLibrary.ensure() or not ClassDB.class_exists("ModelLodNative") or not ClassDB.class_exists("CreatureMeshSliceNative"):
		print("FAIL: ModelLodNative or CreatureMeshSliceNative not loaded")
		TestEnv.clean()
		quit(1)
		return

	_test_model_lod_weld_and_remap()
	_test_model_lod_parts()
	_test_model_lod_tubes()
	_test_model_lod_coplanar_and_compact()
	_test_model_lod_tree_cards_and_crown()
	_test_model_lod_pipeline_and_switches()
	_test_creature_slice_leg_and_parts()
	_test_creature_slice_worm_and_anim_parts()
	_test_creature_real_precut()
	_run_benchmarks()

	ModelLods.finish_all()
	TestEnv.clean()
	print("model_lod_slice_native_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(1 if fails > 0 else 0)


func _test_model_lod_weld_and_remap() -> void:
	var nat: RefCounted = ClassDB.instantiate("ModelLodNative")

	# Two surfaces sharing a corner at (1, 0, 0), plus non-indexed second surface.
	var v0 := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0),
		Vector3(1.0001, 0, 0), Vector3(0, 1, 0), Vector3(1, 1, 0),
	])
	var n0 := PackedVector3Array([
		Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1),
		Vector3(0, 0, -1), Vector3(0, 1, 0), Vector3(0, 0, -1),
	])
	var i0 := PackedInt32Array([0, 1, 2, 3, 4, 5])
	var v1 := PackedVector3Array([Vector3(1, 0, 0), Vector3(2, 0, 0), Vector3(1, 1, 0)])
	var n1 := PackedVector3Array([Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)])

	var w: Array = nat.weld_positions([[v0, n0, i0], [v1, n1, null]])
	var wv: PackedVector3Array = w[0]
	var wi: PackedInt32Array = w[1]
	var remap: PackedInt32Array = w[2]
	_check(wv.size() == 5 and wi.size() == 9 and remap.size() == 9,
		"weld_positions merges coincident vertices across surfaces (verts=%d, idx=%d)" % [wv.size(), wi.size()])
	_check(remap[1] == remap[3] and remap[1] == remap[6],
		"weld_positions maps near-coincident vertices to same welded id")

	# With material rows, same position in different rows stays separate.
	var rows := PackedFloat32Array([0.0, 0.0, 0.0, 1.0, 0.0, 1.0])
	var wr: Array = nat.weld_positions([[v0, n0, i0]], rows)
	_check((wr[0] as PackedVector3Array).size() == 5 and (wr[2] as PackedInt32Array)[1] != (wr[2] as PackedInt32Array)[3],
		"weld_positions separates same-position vertices across material rows")

	# Winding & smooth normals.
	# Clockwise around +Z from +Z view: (0,0,0) -> (0,1,0) -> (1,0,0), cross = (0,1,0)x(1,0,0) = (0,0,-1).
	var cw_v := PackedVector3Array([Vector3(0, 0, 0), Vector3(0, 1, 0), Vector3(1, 0, 0)])
	var cw_n := PackedVector3Array([Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)])
	_check(nat.winding(cw_v, cw_n, null) < 0.0 and nat.winding(cw_v, null, null) < 0.0,
		"winding returns -1 for Godot CW front-face or missing normals")
	var ccw_v := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
	_check(nat.winding(ccw_v, cw_n, null) > 0.0, "winding returns +1 when cross aligns with normals")

	var sn: PackedVector3Array = nat.smooth_normals(wv, wi, -1.0)
	_check(sn.size() == wv.size() and is_equal_approx(sn[0].length(), 1.0),
		"smooth_normals returns normalized per-welded-vertex normals")

	# Remap simplified vertices picks original vertex whose normal best fits simplified face.
	# Welded vertex 1 has owners [1 (normal +Z), 3 (normal -Z)].
	var w_single: Array = nat.weld_positions([[v0, n0, i0]])
	var swv: PackedVector3Array = w_single[0]
	var sremap: PackedInt32Array = w_single[2]
	# Face (0, 2, 1) with sign = -1.0 -> (v[2]-v[0]) x (v[1]-v[0]) * -1 = (0,1,0)x(1,0,0)*-1 = (0,0,+1).
	var lod_pos_z := PackedInt32Array([sremap[0], sremap[2], sremap[1]])
	var mapped_pos: PackedInt32Array = nat.remap_simplified_vertices(swv, n0, sremap, lod_pos_z, -1.0)
	# Face (0, 1, 2) with sign = -1.0 -> (1,0,0)x(0,1,0)*-1 = (0,0,-1).
	var lod_neg_z := PackedInt32Array([sremap[0], sremap[1], sremap[2]])
	var mapped_neg: PackedInt32Array = nat.remap_simplified_vertices(swv, n0, sremap, lod_neg_z, -1.0)
	_check(mapped_pos[2] == 1 and mapped_neg[1] == 3,
		"remap_simplified_vertices picks best-fitting normal owner (%d vs %d)" % [mapped_pos[2], mapped_neg[1]])


func _test_model_lod_parts() -> void:
	var nat: RefCounted = ClassDB.instantiate("ModelLodNative")
	# Part 0: 4x4x4 box (long >= 3*err for err=0.5); Part 1: thin pole 0.2x2.0x0.2 (long=2.0 >= 1.5);
	# Part 2: tiny 0.2x0.2x0.2 cube (long=0.2 < 1.5).
	var verts := PackedVector3Array([
		# Part 0 (0..3)
		Vector3(0, 0, 0), Vector3(4, 0, 0), Vector3(0, 4, 0), Vector3(0, 0, 4),
		# Part 1 (4..7)
		Vector3(6, 0, 0), Vector3(6.2, 0, 0), Vector3(6, 2, 0), Vector3(6, 0, 0.2),
		# Part 2 (8..10)
		Vector3(8, 0, 0), Vector3(8.2, 0, 0), Vector3(8, 0.2, 0),
	])
	var idx := PackedInt32Array([
		0, 1, 2, 0, 2, 3,
		4, 5, 6, 4, 6, 7,
		8, 9, 10,
	])
	var parts := ModelLods.Parts.new(verts, idx)
	_check(parts.boxes.size() == 3, "Parts union-find identifies 3 connected parts (got %d)" % parts.boxes.size())
	_check(parts.whole.size.is_equal_approx(Vector3(8.2, 4.0, 4.0)), "Parts computes whole AABB")

	# Keeping Part 0 and Part 1 at error=0.5 (whole bounds within 0.75: 8.2 - 6.2 = 2.0 > 0.75 if Part 2 dropped!).
	# Test with error=0.5 when all 3 parts kept vs Part 1 dropped vs Part 2 dropped at larger error=1.5.
	var keep_all := idx
	var drop_pole := PackedInt32Array([0, 1, 2, 0, 2, 3, 8, 9, 10])
	var drop_tiny_only := PackedInt32Array([0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7])
	_check(parts.kept_by(keep_all, 0.5), "parts_kept_by accepts full LOD")
	_check(not parts.kept_by(drop_pole, 0.5), "parts_kept_by rejects LOD missing thin pole >= KEEP_PARTS * err")
	# At error=1.5: slack=2.25 (>= 2.0 diff from dropping x=8.2), keep_min=4.5 (> tiny 0.2, > pole 2.0).
	# Wait: for error=0.6 with Part 2 placed inside Part 0's x-range, test tiny part inside silhouette!
	var verts_in := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(4, 0, 0), Vector3(0, 4, 0), Vector3(0, 0, 4),
		Vector3(2, 0, 0), Vector3(2.2, 0, 0), Vector3(2, 2.0, 0), Vector3(2, 0, 0.2),
		Vector3(1, 0, 0), Vector3(1.2, 0, 0), Vector3(1, 0.2, 0),
	])
	var parts_in := ModelLods.Parts.new(verts_in, idx)
	_check(parts_in.kept_by(drop_tiny_only, 0.5) and not parts_in.kept_by(drop_pole, 0.5),
		"parts_kept_by allows dropping tiny sub-threshold detail while keeping thin pole")

	# Test remap path in parts_kept_by.
	var remap := PackedInt32Array()
	remap.resize(verts_in.size())
	for k in remap.size():
		remap[k] = k
	_check(nat.parts_kept_by(verts_in, parts_in.part_of, parts_in.boxes, parts_in.whole, drop_tiny_only, 0.5, remap),
		"parts_kept_by supports optional vertex remap")


## The distance from `p` to the nearest of `idx`'s triangles.
func _distance_to(p: Vector3, verts: PackedVector3Array, idx: PackedInt32Array) -> float:
	var best := INF
	for t in range(0, idx.size(), 3):
		var a := verts[idx[t]]
		var b := verts[idx[t + 1]]
		var c := verts[idx[t + 2]]
		for e: Array in [[a, b], [b, c], [c, a]]:
			best = minf(best, p.distance_to(Geometry3D.get_closest_point_to_segment(p, e[0], e[1])))
		var n := (b - a).cross(c - a).normalized()
		var on := p - n * n.dot(p - a)
		if (b - a).cross(on - a).dot(n) >= 0.0 and (c - b).cross(on - b).dot(n) >= 0.0 and (a - c).cross(on - c).dot(n) >= 0.0:
			best = minf(best, absf(n.dot(p - a)))
	return best


## A bent, tapering tube round `path` from radius r0 to r1 (0: ending in one point), open at the ends.
func _add_tube(verts: PackedVector3Array, idx: PackedInt32Array, path: PackedVector3Array, sides: int, r0: float, r1: float) -> void:
	var start := verts.size()
	var rings := path.size()
	for r in rings:
		var radius := lerpf(r0, r1, float(r) / float(rings - 1))
		if radius <= 0.0:
			verts.append(path[r])
			break
		for s in sides:
			var ang := float(s) * TAU / float(sides)
			verts.append(path[r] + Vector3(cos(ang), 0.0, sin(ang)) * radius)
	for r in rings - 1:
		var pointed := r == rings - 2 and r1 <= 0.0
		for s in sides:
			var a := start + r * sides + s
			var b := start + r * sides + (s + 1) % sides
			if pointed:
				idx.append_array([a, b, start + (r + 1) * sides])
			else:
				idx.append_array([a, b, b + sides, a, b + sides, a + sides])


func _test_model_lod_tubes() -> void:
	var nat: RefCounted = ClassDB.instantiate("ModelLodNative")
	var trunk := PackedVector3Array()
	for r in 13:
		trunk.append(Vector3(sin(float(r) * 0.25) * 0.4, float(r) * 0.4, 0.0))
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	_add_tube(verts, idx, trunk, 9, 0.35, 0.02)
	_add_tube(verts, idx, PackedVector3Array([Vector3(1, 2, 0), Vector3(1.3, 2.4, 0), Vector3(1.6, 2.8, 0)]), 5, 0.06, 0.0)
	_add_tube(verts, idx, PackedVector3Array([Vector3(-1, 2, 0), Vector3(-1.4, 2.6, 0.1)]), 3, 0.04, 0.01)
	var tubes := idx.size() / 3
	# A folded leaf of two faces: no tube, so it stays as it is.
	var k := verts.size()
	verts.append_array([Vector3(3, 0, 0), Vector3(4, 0, 0), Vector3(3, 1, 0), Vector3(3, 0, 1)])
	var solid := PackedInt32Array([k, k + 1, k + 2, k, k + 2, k + 3])
	idx.append_array(solid)

	var last := idx.size() / 3
	for error: float in [0.03, 0.06, 0.12]:
		var thin: PackedInt32Array = nat.simplify_tubes(verts, idx, error)
		var worst := 0.0
		for v in verts:
			worst = maxf(worst, _distance_to(v, verts, thin))
		_check(thin.size() / 3 < last and worst <= error + 0.0001,
			"simplify_tubes at %.2f: %d -> %d tris, no vertex further off than %.3f" % [error, idx.size() / 3, thin.size() / 3, worst])
		last = thin.size() / 3
		_check(thin.slice(thin.size() - solid.size()) == solid, "simplify_tubes at %.2f leaves a part that is no tube alone" % error)
		# Every face of the trunk still faces the way the model's do (Godot's front faces wind clockwise).
		var turned := 0
		for t in range(0, thin.size(), 3):
			if thin[t] >= 9 * 13:
				continue
			var a := verts[thin[t]]
			var b := verts[thin[t + 1]]
			var c := verts[thin[t + 2]]
			var mid := (a + b + c) / 3.0
			var out := mid - Vector3(sin(mid.y / 0.4 * 0.25) * 0.4, mid.y, 0.0)
			if (b - a).cross(c - a).dot(out) >= 0.0:
				turned += 1
		_check(turned == 0, "simplify_tubes at %.2f keeps the faces' winding (%d turned)" % [error, turned])
	_check(last < tubes / 4, "simplify_tubes at 0.12 leaves under a quarter of the tubes (%d of %d tris)" % [last, tubes])
	_check(nat.simplify_tubes(verts, idx, 0.0) == idx, "simplify_tubes at 0 changes nothing")
	_check((nat.simplify_tubes(verts, PackedInt32Array(), 0.1) as PackedInt32Array).is_empty(), "simplify_tubes takes an empty mesh")


func _test_model_lod_coplanar_and_compact() -> void:
	# Big quad on y=0 (2 tris) and small same-facing triangle wholly inside one of its tris, plus
	# an opposite-facing triangle on y=0.001.
	var v := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(4, 0, 0), Vector3(4, 0, 4), Vector3(0, 0, 4),  # 0..3: big square
		Vector3(0.5, 0.0005, 0.5), Vector3(2.0, 0.0005, 0.5), Vector3(0.5, 0.0005, 2.0),  # 4..6: small inside (0,1,2) or (0,2,3)
		Vector3(0.5, 0.0005, 2.5), Vector3(2.5, 0.0005, 2.5), Vector3(2.5, 0.0005, 0.5),  # 7..9: overlaps both
	])
	# Tri (0, 2, 1) normal points +Y? (4,0,4) x (4,0,0) = (0, +16, 0). Wait: (0,2,1): (4,0,4)x(4,0,0) -> y = 4*0 - 4*4 = -16 (-Y).
	# Let's make two tris with identical winding (0, 1, 2) and (4, 5, 6) inside (0, 1, 2):
	# (0,0,0), (4,0,0), (4,0,4): centre ~ (2.67, 0, 1.33). Inside it: (2.0, 0, 0.5), (3.5, 0, 0.5), (3.5, 0, 2.0).
	var v2 := PackedVector3Array([
		Vector3(0, 0, 0), Vector3(4, 0, 0), Vector3(4, 0, 4),
		Vector3(2.2, 0.0005, 0.6), Vector3(3.6, 0.0005, 0.6), Vector3(3.6, 0.0005, 2.0),  # same-facing, wholly inside
		Vector3(2.2, 0.0005, 0.6), Vector3(3.6, 0.0005, 2.0), Vector3(3.6, 0.0005, 0.6),  # opposite-facing, inside
	])
	var idx := PackedInt32Array([0, 1, 2, 3, 4, 5, 6, 7, 8])
	var surfs := [[v2]]
	var f: Array = ModelLods.ModelLodsMath.fights(surfs, [idx])
	_check(float(f[0]) > 0.5, "fights detects coplanar overlap area (%.3f)" % float(f[0]))
	var cov: Dictionary = f[2]
	_check(cov.has(0) and (cov[0] as Dictionary).has(3) and not (cov[0] as Dictionary).has(6),
		"fights marks same-facing covered tri (3) and spares opposite-facing tri (6)")

	var cleaned: Array = ModelLods.ModelLodsMath.without_covered(surfs, [idx])
	var cidx: PackedInt32Array = cleaned[0]
	_check(cidx.size() == 6 and cidx[0] == 0 and cidx[3] == 6,
		"without_covered drops covered tri and keeps big + opposite-facing tris (%d idx)" % cidx.size())

	var area: float = ModelLods.ModelLodsMath._surface_area(surfs, [PackedInt32Array([0, 1, 2])])
	_check(is_equal_approx(area, 8.0), "surface_area computes exact triangle area (%.3f)" % area)

	# compact_surface test with attributes.
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v2
	arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([
		Vector3.UP, Vector3.UP, Vector3.UP,
		Vector3.UP, Vector3.UP, Vector3.UP,
		Vector3.DOWN, Vector3.DOWN, Vector3.DOWN,
	])
	arr[Mesh.ARRAY_TEX_UV] = PackedVector2Array([
		Vector2(0, 0), Vector2(1, 0), Vector2(1, 1),
		Vector2(0.2, 0.2), Vector2(0.4, 0.2), Vector2(0.4, 0.4),
		Vector2(0.5, 0.5), Vector2(0.6, 0.6), Vector2(0.7, 0.5),
	])
	var c2 := PackedFloat32Array()
	c2.resize(v2.size() * 4)
	for i in v2.size():
		c2[i * 4] = float(i)
	arr[Mesh.ARRAY_CUSTOM2] = c2
	var comp: Array = ModelLods.ModelLodsMath.compact(arr, cidx)
	_check((comp[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 6
		and (comp[Mesh.ARRAY_INDEX] as PackedInt32Array).size() == 6
		and is_equal_approx((comp[Mesh.ARRAY_CUSTOM2] as PackedFloat32Array)[3 * 4], 6.0),
		"compact_surface remaps used vertices and preserves strided attributes")


func _test_model_lod_tree_cards_and_crown() -> void:
	# Build synthetic crown surface with 32 leaf cards + 12 core tris + 4 solid leaf tris (kind 2).
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var idx := PackedInt32Array()
	for i in 32:
		var ang := float(i) * TAU / 32.0
		var layer := float(i / 8) * 0.8
		var c := Vector3(cos(ang) * 1.5, 2.0 + layer, sin(ang) * 1.5)
		var b := v.size()
		v.append_array([c + Vector3(-0.3, -0.3, 0), c + Vector3(0.3, -0.3, 0), c + Vector3(0.3, 0.3, 0), c + Vector3(-0.3, 0.3, 0)])
		uv.append_array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
		var s := Vector2(0.0, float((i % 7) + 1) * 0.1)
		uv2.append_array([s, s, s, s])
		idx.append_array([b, b + 1, b + 2, b, b + 2, b + 3])
	for i in 12:
		var b := v.size()
		var p := Vector3(float(i % 3) * 0.3, 2.5, float(i / 3) * 0.3)
		v.append_array([p, p + Vector3(0.2, 0, 0), p + Vector3(0, 0.2, 0.2)])
		uv.append_array([Vector2(-1, -1), Vector2(-1, -1), Vector2(-1, -1)])
		uv2.append_array([Vector2(0, 0.5), Vector2(0, 0.5), Vector2(0, 0.5)])
		idx.append_array([b, b + 1, b + 2])
	for i in 4:
		var b := v.size()
		var p := Vector3(float(i) * 0.4, 1.8, 0.0)
		v.append_array([p, p + Vector3(0.2, 0, 0), p + Vector3(0, 0.2, 0.2)])
		uv.append_array([Vector2(-2, -2), Vector2(-2, -2), Vector2(-2, -2)])
		uv2.append_array([Vector2(0, 0.25), Vector2(0, 0.25), Vector2(0, 0.25)])
		idx.append_array([b, b + 1, b + 2])

	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_TEX_UV2] = uv2
	arr[Mesh.ARRAY_INDEX] = idx

	var hv := PackedVector3Array()
	var huv := PackedVector2Array()
	ModelLods.Job.crown_hull([[arr, false]], hv, huv)
	# 32 cards -> 8 puffs (64 tris = 192 verts); 1 core octahedron (8 tris = 24 verts); 4 solid -> 2 puffs (16 tris = 48 verts).
	_check(hv.size() == (64 + 8 + 16) * 3 and huv.size() == hv.size(),
		"crown_hull emits clustered octahedron puffs for cards/core/solid (%d tris)" % (hv.size() / 3))

	# Test crown_arrays decimation & quad_shadows flags.
	var prev_dec := ModelLods.Job.decimate_cards
	var prev_quad := ModelLods.Job.quad_shadows
	ModelLods.Job.decimate_cards = false
	ModelLods.Job.quad_shadows = false
	var av_poly := PackedVector3Array()
	var auv_poly := PackedVector2Array()
	ModelLods.Job.crown_arrays(arr, false, av_poly, auv_poly)
	ModelLods.Job.decimate_cards = true
	var av_dec := PackedVector3Array()
	var auv_dec := PackedVector2Array()
	ModelLods.Job.crown_arrays(arr, false, av_dec, auv_dec)
	ModelLods.Job.decimate_cards = false
	ModelLods.Job.quad_shadows = true
	var av_quad := PackedVector3Array()
	var auv_quad := PackedVector2Array()
	ModelLods.Job.crown_arrays(arr, false, av_quad, auv_quad)
	ModelLods.Job.decimate_cards = prev_dec
	ModelLods.Job.quad_shadows = prev_quad

	_check(av_dec.size() < av_poly.size(),
		"crown_arrays decimate_cards reduces shadow vertices (%d -> %d)" % [av_poly.size(), av_dec.size()])
	_check(av_quad.size() == (32 * 2 + 12 + 4) * 3,
		"crown_arrays quad_shadows emits 2 tris per card + core + solid (%d tris)" % (av_quad.size() / 3))

	# parse_tree_cards + pick_tree_cards + build_tree_card_surface.
	var nat: RefCounted = ClassDB.instantiate("ModelLodNative")
	var parsed: Dictionary = nat.parse_tree_cards(arr, idx)
	var centers: PackedVector3Array = parsed["centers"]
	var non_card: PackedInt32Array = parsed["non_card"]
	_check(centers.size() == 32 and non_card.size() == (12 + 4) * 3,
		"parse_tree_cards groups 32 cards and separates 16 non-card tris (cards=%d, non_card=%d)" % [centers.size(), non_card.size() / 3])
	# A corner that is no number leaves every card's middle a number: the cards are sorted by them.
	var odd := arr.duplicate()
	var odd_verts := (odd[Mesh.ARRAY_VERTEX] as PackedVector3Array).duplicate()
	odd_verts[idx[0]] = Vector3(NAN, NAN, NAN)
	odd[Mesh.ARRAY_VERTEX] = odd_verts
	var numbers := true
	for c: Vector3 in nat.parse_tree_cards(odd, idx)["centers"]:
		numbers = numbers and c.is_finite()
	_check(numbers, "parse_tree_cards: a corner that is no number gives no card such a middle")

	var kept: PackedInt32Array = nat.pick_tree_cards(centers.size(), 4, 8)
	_check(kept.size() == 8, "pick_tree_cards keeps every 4th card down to min 8 (%d)" % kept.size())
	var card_surf: Array = nat.build_tree_card_surface(arr, centers, parsed["starts"], parsed["tris"], kept, 2.0, non_card)
	var sv: PackedVector3Array = card_surf[Mesh.ARRAY_VERTEX]
	var si: PackedInt32Array = card_surf[Mesh.ARRAY_INDEX]
	_check(si.size() == (8 * 2 + 16) * 3 and sv.size() == 8 * 4 + 16 * 3,
		"build_tree_card_surface emits 8 scaled cards + 16 core tris (%d tris, %d verts)" % [si.size() / 3, sv.size()])


func _test_model_lod_pipeline_and_switches() -> void:
	# Multi-surface machine-like mesh >= 200 tris through surface_lods + levels.
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var idx := PackedInt32Array()
	var segs := 16
	var rings := 10
	for r in rings + 1:
		var y := float(r) * 0.25
		var rad := 0.8 + 0.15 * sin(float(r))
		for s in segs:
			var ang := float(s) * TAU / float(segs)
			var dir := Vector3(cos(ang), 0.0, sin(ang))
			v.append(Vector3(dir.x * rad, y, dir.z * rad))
			n.append(dir)
	for r in rings:
		for s in segs:
			var s1 := (s + 1) % segs
			var a := r * segs + s
			var b := r * segs + s1
			var c := (r + 1) * segs + s1
			var d := (r + 1) * segs + s
			idx.append_array([a, b, c, a, c, d])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_NORMAL] = n
	arr[Mesh.ARRAY_INDEX] = idx
	var slods: Dictionary = ModelLods.ModelLodsMath.surface_lods(v, n, idx)
	_check(not slods.is_empty(), "surface_lods generates simplified LODs on 320-tri cylinder (%d LODs)" % slods.size())
	var lvls: Array = ModelLods.ModelLodsMath.levels([[v, n, idx, null, arr]], [slods], false, true)
	_check(not lvls.is_empty(), "levels generates valid LOD levels (%d levels)" % lvls.size())


func _make_segmented_creature_mesh(is_worm: bool) -> Array:
	# Closed multi-ring capsule along Z (or Y for worm) with UV.x = 0, plus 2 limb cubes (UV.x = 1, 2).
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var c0 := PackedFloat32Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var idx := PackedInt32Array()

	var segs := 12
	var rings := 16
	var coords: Array[float] = []
	for r in rings + 1:
		if is_worm:
			coords.append(lerpf(0.0, 3.6, float(r) / float(rings)))
		else:
			coords.append(lerpf(-1.2, 1.2, float(r) / float(rings)))

	var add_vert := func(pos: Vector3, nrm: Vector3, ux: float, limb_b: int) -> void:
		v.append(pos)
		n.append(nrm)
		uv.append(Vector2(ux, 0.5))
		uv2.append(Vector2(0.1, 0.2))
		c0.append_array([ux, 0.25, 0.5, 1.0])
		bones.append_array([limb_b, 0, 0, 0])
		weights.append_array([1.0, 0.0, 0.0, 0.0])

	# Bottom cap center (ring 0) and top cap center (ring rings).
	for r in rings + 1:
		var t := float(r) / float(rings)
		var rad := 0.35 + 0.15 * sin(t * PI)
		for s in segs:
			var ang := float(s) * TAU / float(segs)
			var ca := cos(ang)
			var sa := sin(ang)
			if is_worm:
				add_vert.call(Vector3(ca * rad, coords[r], sa * rad), Vector3(ca, 0.0, sa), 0.0, 0)
			else:
				add_vert.call(Vector3(ca * rad, sa * rad, coords[r]), Vector3(ca, sa, 0.0), 0.0, 0)
	var bot_center := v.size()
	if is_worm:
		add_vert.call(Vector3(0, coords[0], 0), Vector3(0, -1, 0), 0.0, 0)
	else:
		add_vert.call(Vector3(0, 0, coords[0]), Vector3(0, 0, -1), 0.0, 0)
	var top_center := v.size()
	if is_worm:
		add_vert.call(Vector3(0, coords[rings], 0), Vector3(0, 1, 0), 0.0, 0)
	else:
		add_vert.call(Vector3(0, 0, coords[rings]), Vector3(0, 0, 1), 0.0, 0)

	for r in rings:
		for s in segs:
			var s1 := (s + 1) % segs
			var a := r * segs + s
			var b := r * segs + s1
			var c := (r + 1) * segs + s1
			var d := (r + 1) * segs + s
			if is_worm:
				idx.append_array([a, c, d, a, b, c])
			else:
				idx.append_array([a, d, c, a, c, b])
	for s in segs:
		var s1 := (s + 1) % segs
		var tr := rings * segs
		if is_worm:
			idx.append_array([bot_center, s1, s])
			idx.append_array([top_center, tr + s, tr + s1])
		else:
			idx.append_array([bot_center, s, s1])
			idx.append_array([top_center, tr + s1, tr + s])

	# Add 2 limbs (limb 0: uv.x=1, limb 1: uv.x=2), 2 triangles each.
	for li in 2:
		var base := v.size()
		var off := Vector3(1.0 + float(li), 0.0, 0.0)
		add_vert.call(off + Vector3(0, 0, 0), Vector3.UP, float(li + 1), li + 1)
		add_vert.call(off + Vector3(0.2, 0, 0), Vector3.UP, float(li + 1), li + 1)
		add_vert.call(off + Vector3(0.2, 0, 0.2), Vector3.UP, float(li + 1), li + 1)
		add_vert.call(off + Vector3(0, 0, 0.2), Vector3.UP, float(li + 1), li + 1)
		idx.append_array([base, base + 1, base + 2, base, base + 2, base + 3])

	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_NORMAL] = n
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_TEX_UV2] = uv2
	arr[Mesh.ARRAY_CUSTOM0] = c0
	arr[Mesh.ARRAY_BONES] = bones
	arr[Mesh.ARRAY_WEIGHTS] = weights
	arr[Mesh.ARRAY_INDEX] = idx
	return [{"s": 0, "fmt": Mesh.ARRAY_FORMAT_VERTEX | Mesh.ARRAY_FORMAT_NORMAL | Mesh.ARRAY_FORMAT_TEX_UV | Mesh.ARRAY_FORMAT_INDEX, "src": arr}]


func _count_open_edges_after_weld(piece_arrs: Array, cap_arr: Variant) -> int:
	var edges := {}
	var add_mesh_tris := func(arr: Array) -> void:
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		for t in range(0, verts.size() - 2, 3):
			var keys := []
			for k in 3:
				keys.append(Vector3i((verts[t + k] * 500.0).round()))
			for k in 3:
				var a: Vector3i = keys[k]
				var b: Vector3i = keys[(k + 1) % 3]
				if a != b:
					edges[[a, b]] = int(edges.get([a, b], 0)) + 1
	for p: Dictionary in piece_arrs:
		add_mesh_tris.call(p["arrays"])
	if cap_arr is Array:
		add_mesh_tris.call(cap_arr)
	var open := 0
	for e in edges:
		var rev := [e[1], e[0]]
		if int(edges.get(rev, 0)) != int(edges[e]):
			open += 1
	return open


func _test_creature_slice_leg_and_parts() -> void:
	var nat: RefCounted = ClassDB.instantiate("CreatureMeshSliceNative")
	var surfaces := _make_segmented_creature_mesh(false)
	var body_tris := 16 * 12 * 2 + 12 * 2  # 408 body tris

	# Limb extraction + bone weight/custom slicing.
	var leg0: Variant = nat.leg_plan(surfaces, 0)
	var leg1: Variant = nat.leg_plan(surfaces, 1)
	var leg5: Variant = nat.leg_plan(surfaces, 5)
	_check(leg0 is Dictionary and leg1 is Dictionary and leg5 == null,
		"leg_plan extracts limbs 0 and 1 and returns null for absent limb 5")
	if leg0 is Dictionary:
		var p0: Array = (leg0 as Dictionary)["pieces"]
		var a0: Array = (p0[0] as Dictionary)["arrays"]
		_check((a0[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 6
			and (a0[Mesh.ARRAY_BONES] as PackedInt32Array)[0] == 1
			and is_equal_approx((a0[Mesh.ARRAY_WEIGHTS] as PackedFloat32Array)[0], 1.0)
			and is_equal_approx((a0[Mesh.ARRAY_CUSTOM0] as PackedFloat32Array)[0], 1.0),
			"leg_plan preserves vertex count, CUSTOM0, BONES, and WEIGHTS")

	# Body part split (head/thorax/abdomen) + watertightness + bounds.
	var total_part_tris := 0
	var all_caps_watertight := true
	for part_id in 3:
		var plan: Variant = nat.part_plan(surfaces, part_id, 1.0, false)
		_check(plan is Dictionary, "part_plan(%d) produces valid plan" % part_id)
		if plan is Dictionary:
			var pd: Dictionary = plan
			var pieces: Array = pd["pieces"]
			var cap: Variant = pd["cap"]
			_check(cap is Array and ((cap as Array)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() >= 36,
				"part_plan(%d) builds inner-meat cross-section cap (%d verts)" % [
					part_id, ((cap as Array)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() if cap is Array else 0])
			var pv: PackedVector3Array = (pieces[0] as Dictionary)["arrays"][Mesh.ARRAY_VERTEX]
			total_part_tris += pv.size() / 3
			var open := _count_open_edges_after_weld(pieces, cap)
			if open != 0:
				all_caps_watertight = false
			_check(open == 0, "part_plan(%d) piece+cap is watertight (0 open edges, got %d)" % [part_id, open])
			var lo := Vector3(INF, INF, INF)
			var hi := -lo
			for pt: Vector3 in pv:
				lo = lo.min(pt)
				hi = hi.max(pt)
			_check(lo.is_equal_approx(-hi), "part_plan(%d) centroid centers bounds symmetrically" % part_id)
	_check(total_part_tris == body_tris and all_caps_watertight,
		"part_plan partitions 100%% of body tris (%d/%d) with watertight caps" % [total_part_tris, body_tris])


func _test_creature_slice_worm_and_anim_parts() -> void:
	var nat: RefCounted = ClassDB.instantiate("CreatureMeshSliceNative")
	var worm_surfs := _make_segmented_creature_mesh(true)
	var worm_body_tris := 16 * 12 * 2 + 12 * 2
	var total_worm_tris := 0
	for part_id in 3:
		var plan: Variant = nat.part_plan(worm_surfs, part_id, 1.0, true)
		_check(plan is Dictionary, "worm part_plan(%d) produces valid plan" % part_id)
		if plan is Dictionary:
			var pd: Dictionary = plan
			var pieces: Array = pd["pieces"]
			var cap: Variant = pd["cap"]
			total_worm_tris += ((pieces[0] as Dictionary)["arrays"][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
			_check(cap is Array and _count_open_edges_after_weld(pieces, cap) == 0,
				"worm part_plan(%d) piece+cap is watertight" % part_id)
	_check(total_worm_tris == worm_body_tris, "worm part_plan partitions all %d body tris" % worm_body_tris)

	# Direct sliced_arrays check (make_ragdoll_part_nodes path).
	var s0: Dictionary = worm_surfs[0]
	var src_arr: Array = s0["src"]
	var picked := PackedInt32Array([0, 1, 2, 3, 4, 5])
	var res: Array = nat.sliced_arrays([{"s": 0, "fmt": s0["fmt"], "src": src_arr, "v": src_arr[Mesh.ARRAY_VERTEX], "uv": src_arr[Mesh.ARRAY_TEX_UV], "picked": picked}], Vector3(0, 1, 0))
	_check(res.size() == 1 and ((res[0] as Dictionary)["arrays"][Mesh.ARRAY_VERTEX] as PackedVector3Array).size() == 6,
		"sliced_arrays emits packed Mesh.ARRAY_MAX surface arrays")


func _test_creature_real_precut() -> void:
	var path := "res://assets/models/packs/placeholders/big-biter.glb"
	if not FileAccess.file_exists(path):
		print("  skip: big-biter.glb not present")
		return
	var loader := ModelLibrary.Load.new()
	loader.path = path
	loader.combine = true
	loader.run()
	if not loader.ok:
		_check(false, "big-biter.glb load failed")
		return
	var mesh := ModelLibrary._commit_load(loader, []) as ArrayMesh
	var surfaces: Array = []
	for s in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		surfaces.append({"s": s, "fmt": mesh.surface_get_format(s), "src": ModelLods.arrays_of(mesh, s)})
	var nat: RefCounted = ClassDB.instantiate("CreatureMeshSliceNative")
	var all_ok := true
	for part_id in 3:
		var p: Variant = nat.part_plan(surfaces, part_id, 1.0, false)
		if not (p is Dictionary) or not ((p as Dictionary).get("cap") is Array):
			all_ok = false
	for li in 6:
		var lp: Variant = nat.leg_plan(surfaces, li)
		if not (lp is Dictionary):
			all_ok = false
	_check(all_ok, "real big-biter precut plans produce all 3 capped parts + 6 legs via CreatureMeshSliceNative")


func _run_benchmarks() -> void:
	var nat_lod: RefCounted = ClassDB.instantiate("ModelLodNative")
	var nat_slice: RefCounted = ClassDB.instantiate("CreatureMeshSliceNative")

	# 1. ModelLodNative benchmark on ~5,000-triangle mesh.
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var idx := PackedInt32Array()
	var segs := 50
	var rings := 50
	for r in rings + 1:
		for s in segs:
			var ang := float(s) * TAU / float(segs)
			var dir := Vector3(cos(ang), 0.0, sin(ang))
			v.append(Vector3(dir.x, float(r) * 0.1, dir.z))
			n.append(dir)
	for r in rings:
		for s in segs:
			var s1 := (s + 1) % segs
			var a := r * segs + s
			var b := r * segs + s1
			var c := (r + 1) * segs + s1
			var d := (r + 1) * segs + s
			idx.append_array([a, b, c, a, c, d])
	var t0 := Time.get_ticks_usec()
	var w: Array = nat_lod.weld_positions([[v, n, idx]])
	var t_weld := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	var parts: Dictionary = nat_lod.analyze_parts(w[0], w[1])
	var kept: bool = nat_lod.parts_kept_by(w[0], parts["part_of"], parts["boxes"], parts["whole"], w[1], 0.05)
	var t_parts := Time.get_ticks_usec() - t0

	t0 = Time.get_ticks_usec()
	var f: Array = nat_lod.fights([[v]], [idx])
	var t_fights := Time.get_ticks_usec() - t0

	print("BENCH ModelLodNative (5000 tris): weld=%d us, parts=%d us (kept=%s), fights=%d us (area=%.2f)" % [
		t_weld, t_parts, str(kept), t_fights, float(f[0])])

	# 2. CreatureMeshSliceNative benchmark on ~4,000-triangle segmented mesh (+ real big-biter if present).
	var sv := PackedVector3Array()
	var suv := PackedVector2Array()
	var sidx := PackedInt32Array()
	var csegs := 40
	var crings := 50
	for r in crings + 1:
		var z := lerpf(-1.2, 1.2, float(r) / float(crings))
		for s in csegs:
			var ang := float(s) * TAU / float(csegs)
			sv.append(Vector3(cos(ang) * 0.4, sin(ang) * 0.4, z))
			suv.append(Vector2.ZERO)
	for r in crings:
		for s in csegs:
			var s1 := (s + 1) % csegs
			var a := r * csegs + s
			var b := r * csegs + s1
			var c := (r + 1) * csegs + s1
			var d := (r + 1) * csegs + s
			sidx.append_array([a, b, c, a, c, d])
	var sarr := []
	sarr.resize(Mesh.ARRAY_MAX)
	sarr[Mesh.ARRAY_VERTEX] = sv
	sarr[Mesh.ARRAY_TEX_UV] = suv
	sarr[Mesh.ARRAY_INDEX] = sidx
	var csurfs := [{"s": 0, "fmt": Mesh.ARRAY_FORMAT_VERTEX | Mesh.ARRAY_FORMAT_TEX_UV | Mesh.ARRAY_FORMAT_INDEX, "src": sarr}]
	var ts := Time.get_ticks_usec()
	for p in 3:
		nat_slice.part_plan(csurfs, p, 1.0, false)
	var t_slice := Time.get_ticks_usec() - ts
	print("BENCH CreatureMeshSliceNative (4000 tris, 3 parts): total=%d us (%.2f ms/part)" % [
		t_slice, float(t_slice) / 3000.0])

	var bpath := "res://assets/models/packs/placeholders/big-biter.glb"
	if FileAccess.file_exists(bpath):
		var loader := ModelLibrary.Load.new()
		loader.path = bpath
		loader.combine = true
		loader.run()
		if loader.ok:
			var bmesh := ModelLibrary._commit_load(loader, []) as ArrayMesh
			var bsurfs: Array = []
			for s in bmesh.get_surface_count():
				if bmesh.surface_get_primitive_type(s) != Mesh.PRIMITIVE_TRIANGLES:
					continue
				bsurfs.append({"s": s, "fmt": bmesh.surface_get_format(s), "src": ModelLods.arrays_of(bmesh, s)})
			var tb := Time.get_ticks_usec()
			for p in 3:
				nat_slice.part_plan(bsurfs, p, 1.0, false)
			for li in 6:
				nat_slice.leg_plan(bsurfs, li)
			var t_biter := Time.get_ticks_usec() - tb
			print("BENCH CreatureMeshSliceNative (real big-biter 3 parts + 6 legs): total=%d us (%.2f ms/cut)" % [
				t_biter, float(t_biter) / 9000.0])
