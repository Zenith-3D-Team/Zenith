extends SceneTree
## Unit tests for WorldAssetsNative and its 10 P3 GDScript callers.
##   godot --headless --path client -s res://tests/world_assets_native_test.gd

const NativeLibrary := preload("res://scripts/native_library.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const Looks := preload("res://scripts/world/looks.gd")
const PipeInsides := preload("res://scripts/world/pipe_insides.gd")
const PipeCovers := preload("res://scripts/world/pipe_covers.gd")
const DecorSheetBaker := preload("res://scripts/world/decor_sheet_baker.gd")
const VisualTurns := preload("res://scripts/world/visual_turns.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

var fails := 0


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	NativeLibrary.ensure()
	check(ClassDB.class_exists(&"WorldAssetsNative"), "WorldAssetsNative registered")
	if fails == 0:
		var nat: Object = ClassDB.instantiate(&"WorldAssetsNative")
		check(nat != null, "WorldAssetsNative instantiated")
		if nat != null:
			_test_model_packs(nat)
			_test_item_models(nat)
			_test_looks()
			_test_pipe_insides()
			_test_pipe_covers(nat)
			_test_decor_baker()
			_test_ups_governor(nat)
			_test_predicted(nat)
			_test_underground_pairs(nat)
			_test_visual_turns()
	print("WORLD_ASSETS_NATIVE FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)


func _test_model_packs(nat: Object) -> void:
	check(ModelPacks.variant_base("coal-2") == "coal", "variant_base coal-2")
	check(ModelPacks.variant_base("assembling-machine-2") == "", "variant_base numbered proto skipped")
	var names := {"coal": "a", "coal-1": "b", "coal-3": "c"}
	var v_nogap: Array = ModelPacks.variants_in(names, "coal", false)
	check(v_nogap == ["coal", "coal-1", "coal-3"], "variants_in basic")
	check(ModelPacks.alias_name("item/coal-ore-2", {"coal-ore": "coal"}) == "item/coal-2", "alias_name")
	var aliased: Dictionary = ModelPacks._aliased({"coal-ore": "p1", "coal-ore-2": "p2"}, {"coal-ore": "coal"})
	check(aliased.get("coal") == "p1" and aliased.get("coal-2") == "p2", "_aliased")
	nat.call(&"set_known_names", {"pipe": true, "transport-belt": true})
	check(str(nat.call(&"pack_family", "inserter-arm-basic-upper")) == "inserter", "pack_family prefix")
	check(str(nat.call(&"pack_family", "rocket-silo-rocket")) == "rocket-silo", "pack_family part")
	check(str(nat.call(&"pack_family", "underground-belt-input")) == "underground-belt", "pack_family always suffix")
	check(ModelPacks.provides({"models": {"iron-ore-rich": "x"}}, "iron-ore"), "provides ore suffix")
	var found := [
		{"id": "dir:B", "title": "Beta", "kind": "dir"},
		{"id": "dir:A", "title": "Alpha", "kind": "dir"},
		{"id": "builtin:factorio", "title": "Factorio", "kind": "builtin"},
	]
	var ord: Array = ModelPacks.ordered(found, ["dir:B"], ["dir:A"])
	check(ord.size() == 3 and str(ord[0]["id"]) == "dir:A" and not bool(ord[0]["on"]), "ordered new pack on top + off")
	check(str(ord[1]["id"]) == "dir:B" and bool(ord[1]["on"]), "ordered saved pack")
	check(str(ord[2]["id"]) == "builtin:factorio", "ordered builtin last")


func _test_item_models(nat: Object) -> void:
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(9, 9, 9)
	])
	arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([
		Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 1, 0)
	])
	arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var compact: Array = nat.call(&"compact_lod_arrays", arr, PackedInt32Array([0, 1, 2]))
	var cv: PackedVector3Array = compact[Mesh.ARRAY_VERTEX]
	check(cv.size() == 3, "compact_lod_arrays drops unused vertex")
	var welded: Array = nat.call(&"weld_for_lod", compact, PackedColorArray(), true)
	var wv: PackedVector3Array = welded[Mesh.ARRAY_VERTEX]
	check(wv.size() == 3, "weld_for_lod keeps 3 distinct verts")
	var uv_arr := arr.duplicate()
	uv_arr[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(0, 0)])
	var img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	img.fill(Color(1.0, 0.5, 0.25, 1.0))
	var baked: PackedColorArray = nat.call(&"bake_uv_colors", uv_arr, img, Color.WHITE)
	check(baked.size() == 4 and baked[0].r > 0.9, "bake_uv_colors samples image")


func _test_looks() -> void:
	var j: Variant = Looks.from_json({"tonemap": 2.0, "tint": [0.5, 0.25, 0.75], "ang": [10.0, 20.0]})
	check(j is Dictionary and j["tonemap"] is int and int(j["tonemap"]) == 2, "looks from_json tonemap int")
	check(j["tint"] is Color and absf((j["tint"] as Color).g - 0.25) < 0.001, "looks from_json Color")
	check(j["ang"] is Vector2 and absf((j["ang"] as Vector2).y - 20.0) < 0.001, "looks from_json Vector2")
	var row := [1.0, 3.0, 5.0]
	check(absf(float(Looks._blended(row, 0.5, true)) - 3.0) < 0.001, "looks _blended morning")
	check(absf(float(Looks._blended(row, 0.5, false)) - 2.0) < 0.001, "looks _blended evening")
	var halves: Array = Looks.env_halves(Color.WHITE, 0.5, Color(1, 1, 1, 1), Vector3(0, 1, 0), {"env_ground": Color(0.5, 0.5, 0.5, 1.0)})
	check(halves.size() == 2 and (halves[0] as Vector3).x > 0.4, "looks env_halves")


func _test_pipe_insides() -> void:
	var prev_en := PipeInsides.enabled
	PipeInsides.enabled = true
	check(PipeInsides.wanted("pipe-straight-horizontal-window"), "pipe_insides wanted window")
	check(not PipeInsides.wanted("assembling-machine-1"), "pipe_insides wanted rejects non-pipe")
	PipeInsides.enabled = prev_en
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
	arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)])
	arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var added := PipeInsides.add(arr)
	check(added == 1 and (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size() == 6, "pipe_insides add doubles tris")
	var added_again := PipeInsides.add(arr)
	check(added_again == 0, "pipe_insides add idempotent")


func _test_pipe_covers(nat: Object) -> void:
	var ports: Array = PipeCovers.ports([[0.0, -1.0, 0, "i"], [0.0, 1.0, 8, "o"]], "assembling-machine", 1)
	check(ports.size() == 1 and int(ports[0][2]) == 0, "pipe_covers ports input filter")
	var pls: Array = PipeCovers.places(ports, 1, Transform3D.IDENTITY)
	check(pls.size() == 1, "pipe_covers places mask")
	var s_arr := []
	s_arr.resize(Mesh.ARRAY_MAX)
	s_arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-0.2, 0.2, 0), Vector3(0.2, 0.2, 0), Vector3(0, 0.5, 0)])
	s_arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)])
	s_arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var e_arr := []
	e_arr.resize(Mesh.ARRAY_MAX)
	e_arr[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(-0.2, 0.2, 0), Vector3(0.2, 0.2, 0), Vector3(0, 0.5, 0),
		Vector3(-0.2, 0.2, -0.5), Vector3(0.2, 0.2, -0.5), Vector3(0, 0.5, -0.5)
	])
	e_arr[Mesh.ARRAY_NORMAL] = PackedVector3Array([
		Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1),
		Vector3(0, 0, -1), Vector3(0, 0, -1), Vector3(0, 0, -1)
	])
	e_arr[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 3, 4, 5])
	var cap: Array = nat.call(&"pipe_cover_extract_cap", [e_arr], [s_arr], false, true, -0.505)
	check(cap.size() == 1, "pipe_cover_extract_cap extracts residual cap")


func _test_decor_baker() -> void:
	var job := DecorSheetBaker.PostJob.new()
	job.width = 2
	job.height = 1
	job.bgra = true
	job.gpu_dilated = true
	job.upload_on_worker = false
	job.bytes = PackedByteArray([10, 20, 30, 255, 40, 50, 60, 0])
	DecorSheetBaker.post_process(job)
	check(not job.empty and job.image != null, "decor_baker post_process non-empty")
	if job.image != null:
		var px: Color = job.image.get_pixel(0, 0)
		check(absf(px.r - 30.0 / 255.0) < 0.01 and absf(px.b - 10.0 / 255.0) < 0.01, "decor_baker BGRA->RGBA swap")
	var job_empty := DecorSheetBaker.PostJob.new()
	job_empty.width = 1
	job_empty.height = 1
	job_empty.bytes = PackedByteArray([1, 2, 3, 0])
	DecorSheetBaker.post_process(job_empty)
	check(job_empty.empty, "decor_baker detects empty sheet")


func _test_ups_governor(nat: Object) -> void:
	var ord: Array = nat.call(&"governor_order", true, true, false)
	check(not ord.is_empty() and str(ord[-1][0]) == "far", "ups_governor order belts last")
	check(absf(float(nat.call(&"governor_limit_with", "fps", 0.0, 45.0)) - 45.0) < 0.01, "ups_governor limit_with unlimited fps")
	check(absf(float(nat.call(&"governor_limit_with", "rate", 1.0, 3.0)) - 3.0) < 0.01, "ups_governor limit_with rate max")
	var samples := [[0.0, 0], [1.5, 90], [3.0, 180]]
	var meas: float = float(nat.call(&"governor_measure_ups", samples, 3.0, 3.0, true))
	check(absf(meas - 60.0) < 0.1, "ups_governor measure_ups 60")


func _test_predicted(nat: Object) -> void:
	var counts: Dictionary = nat.call(&"predicted_unpaid_counts", PackedStringArray(["a", "b", "a"]))
	check(int(counts.get("a", 0)) == 2 and int(counts.get("b", 0)) == 1, "predicted_unpaid_counts")
	var hit: int = int(nat.call(&"predicted_find_spend_idx",
		PackedVector2Array([Vector2(1, 2), Vector2(3, 4)]),
		PackedInt32Array([10, 20]),
		PackedByteArray([0, 0]), 20, Vector2(3, 4)))
	check(hit == 1, "predicted_find_spend_idx")
	var keep: PackedInt32Array = nat.call(&"predicted_prune_spends",
		PackedInt32Array([100, 100]), PackedInt32Array([1000, 5000]), PackedByteArray([0, 0]),
		130, 5500, 20, 600, 4000)
	check(keep.size() == 1 and keep[0] == 1, "predicted_prune_spends drops refused")


func _test_underground_pairs(nat: Object) -> void:
	var v_e: Vector2 = Vector2(nat.call(&"underground_dir_vec", 4))
	check(v_e == Vector2(1, 0), "underground_dir_vec east")
	check(int(nat.call(&"underground_pipe_across_mask", Vector2(1, 0))) == 5, "underground_pipe_across_mask")
	check(bool(nat.call(&"underground_side_load_matches", "transport-belt", Vector2(0, 1), 0, "i", Vector2(0, 0))), "underground_side_load_matches")
	var tmark: Dictionary = nat.call(&"underground_tunnel_mark", Vector2(1, 2), Vector2(1, 0), Color(1.0, 0.75, 0.0, 0.95), true)
	check(str(tmark["k"]) == "tunnel" and bool(tmark["arrow"]), "underground tunnel mark")


func _test_visual_turns() -> void:
	var ep := ProtoDB.EntityProto.new()
	ep.name = "assembling-machine-1"
	ep.type = "assembling-machine"
	ep.tile_size = Vector2i(3, 3)
	check(VisualTurns.eligible(ep, {}), "visual_turns eligible square assembler")
	check(not VisualTurns.eligible(ep, {"fb": [1]}), "visual_turns rejects fluid box")
	ep.name = "railgun-turret"
	ep.type = "ammo-turret"
	check(not VisualTurns.eligible(ep, {}), "visual_turns rejects directional turret")
	VisualTurns.expect(42, Vector2(5, 5), 4)
	check(VisualTurns.expecting(), "visual_turns expecting")
	var claimed := VisualTurns.claim("test_sid_wa", 999, 42, Vector2(5, 5), 0)
	check(claimed and VisualTurns.quarters("test_sid_wa", 999) == 1, "visual_turns claim + quarters")
	VisualTurns.forget("test_sid_wa", 999)
