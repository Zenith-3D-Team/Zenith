extends SceneTree
## (perf/lt-arm-lod) Lighter far resting inserter arms by Settings > Graphics > Geometry detail (`--arm-lod`):
## Full draws exactly as before (every arm mesh whole, FAR chunks' arms casting, no stick); Balanced casts only in
## NEAR shadow-tier chunks and draws a far region's arm meshes at a coarser ModelLods level while a near one stays
## whole; Light also rests a chunk whose tiles are a few pixels as the 3-box stick; `--arm-lod=old` (Arms.arm_lod
## false) is Full at every level; back to Full is as before again. Live arms are not touched (rest only).
## Then a census of a larger scene (resting-arm triangles, shadow casters and the triangles they cast) at each level.
## Uses FUE5's inserter (its upper arm has a ModelLods level; the test rig's parts are too small for any).
## `-- --force-old`: runs every case with Arms.arm_lod false, to show the checks fail without the change.
## Inserter arms are C++ only (perf/cpp-hot-paths): every case runs through InserterArmsNative (index rows, rest_batches);
## the test is skipped when the native library is not built.
## Run: godot --headless --audio-driver Dummy --path client --log-file <abs> --script res://tests/rest_arm_lod_test.gd

const Arms := preload("res://scripts/world/inserter_arms.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const ModelLods := preload("res://scripts/world/model_lods.gd")
const ModelRig := preload("res://scripts/world/model_rig.gd")
const TestEnv := preload("res://tests/test_env.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const RIG_GLB := "res://assets/models/packs/fue5/inserter.glb"
const NEAR := Vector2i(0, 0)  # region (0, 0): the camera stands over it
const FAR := Vector2i(6, 0)  # region (3, 0): ~180 tiles out
const VERY_FAR := Vector2i(40, 0)  # region (20, 0): ~1,270 tiles out, a tile ~1 px
const KINDS := {1: "test-rig-inserter", 4: "test-modded-arm"}

var failures := 0
var passes := 0
var force_old := false


class Rec:
	var pos := Vector2.ZERO
	var proto_id := 1
	var dir := 0
	var extra := {}
	var unit := 0
	var key: Variant = 0
	var chunk := Vector2i.ZERO


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}
	var behind_cull: Object = null
	## world.gd _update_lods' measure the arms read.
	var lod_at := Vector3.ZERO
	var lod_per_tile := -1.0
	var lod_flat := -1.0


class StubChunk:
	var entities := {}
	var shadow_tier := 2


class StubBelts extends Node3D:
	var t := -1.0
	func drawn_tick() -> float:
		return t
	func item_height() -> float:
		return 0.0


func check(cond: bool, what: String) -> void:
	if cond:
		passes += 1
	else:
		failures += 1
		print("FAIL ", what)


func _initialize() -> void:
	print("--- Running rest_arm_lod_test ---")
	TestEnv.isolate("rest_arm_lod_test")
	force_old = "--force-old" in OS.get_cmdline_user_args()
	if not (NativeLibrary.ensure() and ClassDB.class_exists("InserterArmsNative")):
		print("rest_arm_lod_test: InserterArmsNative not built, skipped")
		quit(0)
		return
	Arms.native_pose = false
	Arms.native_loop = false
	Arms.native_ingest = false
	Arms.native_ingest2 = false
	Arms.belt_clock = true
	Arms.rest_arms = true
	Arms.rest_box_fallback = false
	Arms.rest_shadows_live = true
	Arms.rest_basic_live = true
	Arms.sprite_arms = true
	var saved := [Arms.rest_region, Arms.arm_lod, Arms.detail_override, ModelLods.lod_threshold, ModelLods.distance_scale,
		ModelLods.quality_name]
	ModelLods.lod_threshold = 4.0  # (Medium's pixels)
	ModelLods.distance_scale = 1.0
	ModelLods.quality_name = "medium"
	var ld = ModelLibrary.Load.new()
	ld.path = ProjectSettings.globalize_path(RIG_GLB)
	ld.rig_wanted = true
	ld.run()
	if ld.rig.is_empty():
		check(false, "FUE5's inserter is read as an arm rig")
	else:
		var rig: Dictionary = ModelLibrary._commit_rig(ld.rig, KINDS[1])
		var with_levels := _make_levels(rig)
		check(with_levels > 0, "a rig mesh has ModelLods levels (%d)" % with_levels)
		for region in [2, 0]:
			Arms.rest_region = region
			_cases(rig)
		Arms.rest_region = 0
		_walking(rig)
		Arms.rest_region = 2
		_census(rig, "FUE5")
		# `-- --census-rig=<abs .glb>`: the census again with another inserter model (the Zenith pack's, for numbers).
		for a: String in OS.get_cmdline_user_args():
			if a.begins_with("--census-rig="):
				var other = ModelLibrary.Load.new()
				other.path = a.substr(13)
				other.rig_wanted = true
				other.run()
				if not other.rig.is_empty():
					var other_rig: Dictionary = ModelLibrary._commit_rig(other.rig, KINDS[1])
					_make_levels(other_rig)
					_census(other_rig, other.path.get_file())
	Arms.rest_region = saved[0]
	Arms.arm_lod = saved[1]
	Arms.detail_override = saved[2]
	ModelLods.lod_threshold = saved[3]
	ModelLods.distance_scale = saved[4]
	ModelLods.quality_name = saved[5]
	print("rest_arm_lod_test: %s (%d passed, %d failed)" % ["PASS" if failures == 0 else "FAIL", passes, failures])
	quit(1 if failures > 0 else 0)


## Every rig mesh's ModelLods levels made now (the game makes them on workers as the arms ask), how many have any.
func _make_levels(rig: Dictionary) -> int:
	var meshes: Array = rig["meshes"]
	for m: Variant in meshes:
		if m is ArrayMesh:
			ModelLods.proxy_for(m)
	var n := 0
	while ModelLods.busy() and n < 100000:
		ModelLods.poll()
		ModelLods.finish_all()
		n += 1
	var out := 0
	for m: Variant in meshes:
		if m is Mesh and not ModelLods.levels(m).is_empty():
			out += 1
	return out


func _protos() -> ProtoDB:
	var protos := ProtoDB.new()
	for id: int in KINDS:
		var p := ProtoDB.EntityProto.new()
		p.id = id
		p.name = KINDS[id]
		p.type = "inserter"
		p.color = Color(0.2, 0.45, 0.8)
		protos.entities[id] = p
		protos.entities_by_name[p.name] = p
	return protos


func _arms(world: StubWorld, protos: ProtoDB, rig: Dictionary) -> Arms:
	var arms := Arms.new()
	arms._ready()
	arms.protos = protos
	arms.world = world
	var ends := {"x": {"ip": [0, -1], "id": [0, 1.2], "rs": 0.014, "es": 0.035}}
	arms.eprops = {1: ends, 4: ends}
	arms._native = ClassDB.instantiate("InserterArmsNative")  # (the index's native rows and rest_batches)
	var ver := ModelLibrary.ModelPacks.version
	arms._rigs_packs = ver
	arms._parts_packs = ver
	arms._sprite_version = ver
	arms._rest_pack_ver = ver
	var entry := rig.duplicate()
	var mmis: Array = []
	for p in ModelRig.Part.size():
		var m: Variant = (rig["meshes"] as Array)[p]
		if m == null:
			mmis.append(null)
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = m
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		arms.add_child(mmi)
		mmis.append(mmi)
	entry["mmis"] = mmis
	arms._rigs[KINDS[1]] = entry
	arms._rigs[KINDS[4]] = {}
	arms._model_parts[KINDS[4]] = null
	for id: int in KINDS:
		arms._sprite_known[KINDS[id]] = {}
	arms.belts = StubBelts.new()
	arms.add_child(arms.belts)
	return arms


func _frame(arms: Arms, t: float) -> void:
	(arms.belts as StubBelts).t = t
	arms._process(1.0 / 60.0)
	arms.sync_arms()


## Frames until every chunk is worked out and every region put together (and picked again) and every shadow set.
func _settle(arms: Arms, t: float) -> void:
	for f in 3000:
		arms._rest_wait = 0.0
		_frame(arms, t + f * 0.01)
		if f >= 4 and arms._rest_dirty.is_empty() and arms._rest_now.is_empty() and arms._rest_3d_upload.is_empty() 				and arms._lod_key_at >= arms._lod_keys.size():
			break
	for k: Vector2i in arms._rest_3d_mmis:
		arms._sync_rest_3d_shadow(k)


## A camera (perspective, Medium's 4 px at 1080 lines, 45 degrees) 30 tiles over the near region.
func _view(world: StubWorld) -> void:
	world.lod_at = Vector3(16.0, 30.0, 16.0)
	world.lod_per_tile = ModelLods.lod_threshold * 2.0 * tan(deg_to_rad(45.0) * 0.5) / 1080.0
	world.lod_flat = -1.0


func _add(world: StubWorld, c: Vector2i, unit: int, proto_id: int, i: int) -> void:
	var rec := Rec.new()
	rec.unit = unit
	rec.proto_id = proto_id
	rec.pos = Vector2(c.x * 32 + 2.5 + (i * 3) % 28, c.y * 32 + 2.5 + ((i * 3) / 28) * 2 % 28)
	rec.dir = [0, 4, 8, 12][i % 4]
	rec.chunk = c
	world.entities[rec.unit] = rec
	world.chunks[c].entities[rec.unit] = rec


## Per region key and arm mesh: [drawn mesh is the whole one, shadow casting, instances]; plus stick arms.
func _snapshot(arms: Arms, rig: Dictionary) -> Dictionary:
	var out := {}
	var names := {}
	var meshes: Array = rig["meshes"]
	for p in meshes.size():
		if meshes[p] is Mesh:
			names[meshes[p]] = "part%d" % p
	for k: Vector2i in arms._rest_3d_mmis:
		var d: Dictionary = arms._rest_3d_mmis[k]
		for m: Variant in d:
			var mmi := d[m] as MultiMeshInstance3D
			if mmi == null or mmi.multimesh.visible_instance_count <= 0:
				continue
			var tag := "%s|%s" % [k, names.get(m, "basic")]
			out[tag] = [mmi.multimesh.mesh == m, int(mmi.cast_shadow), mmi.multimesh.visible_instance_count]
	out["stick"] = arms.rest_count
	out["rigs"] = arms.rest_rig_count
	return out


## The key a chunk's arms are drawn under, and the rig part whose levels exist.
func _key(c: Vector2i) -> Vector2i:
	if Arms.rest_region <= 1:
		return c
	return Vector2i(floori(float(c.x) / Arms.rest_region), floori(float(c.y) / Arms.rest_region))


func _cases(rig: Dictionary) -> void:
	var label := "region %d" % Arms.rest_region if Arms.rest_region > 1 else "per chunk"
	var protos := _protos()
	var world := StubWorld.new()
	root.add_child(world)
	for c: Vector2i in [NEAR, FAR, VERY_FAR]:
		var cv := StubChunk.new()
		cv.shadow_tier = 2 if c == NEAR else 1
		world.chunks[c] = cv
	var unit := 100
	for c: Vector2i in [NEAR, FAR, VERY_FAR]:
		for i in 12:
			_add(world, c, unit, 1, i)
			unit += 1
		_add(world, c, unit, 4, 20)  # (a mod's inserter: the placeholder arm, never levels or stick)
		unit += 1
	_view(world)
	var arms := _arms(world, protos, rig)
	var meshes: Array = rig["meshes"]
	var lod_mesh: Mesh = null
	for m: Variant in meshes:
		if m is Mesh and not ModelLods.levels(m).is_empty():
			lod_mesh = m
			break
	var set_level := func(detail: int, old: bool) -> void:
		Arms.detail_override = detail
		Arms.arm_lod = not old and not force_old
	set_level.call(0, false)
	_settle(arms, 100.0)
	var full := _snapshot(arms, rig)
	check(int(full["rigs"]) == 36, "%s Full: 36 rig arms rest (%d)" % [label, full["rigs"]])
	check(int(full["stick"]) == 0, "%s Full: no stick arms" % label)
	var all_whole := true
	var far_cast := false
	for tag: String in full:
		if full[tag] is Array:
			all_whole = all_whole and bool(full[tag][0])
			if tag.begins_with(str(_key(FAR)) + "|") and int(full[tag][1]) != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
				far_cast = true
	check(all_whole, "%s Full: every arm mesh drawn whole" % label)
	check(far_cast, "%s Full: the FAR chunk's arms cast shadows (as before)" % label)
	var census_full := arms.rest_census()

	# --arm-lod=old: Light asked, Full drawn.
	set_level.call(2, true)
	_settle(arms, 200.0)
	check(_snapshot(arms, rig) == full, "%s --arm-lod=old on Light: as Full" % label)

	# Balanced.
	set_level.call(1, false)
	_settle(arms, 300.0)
	var bal := _snapshot(arms, rig)
	var near_part := "%s|%s" % [_key(NEAR), "part%d" % meshes.find(lod_mesh)]
	var far_part := "%s|%s" % [_key(FAR), "part%d" % meshes.find(lod_mesh)]
	check(bal.has(near_part) and bool(bal[near_part][0]), "%s Balanced: the near region's %s whole" % [label, near_part])
	check(bal.has(far_part) and not bool(bal[far_part][0]), "%s Balanced: the far region's %s at a coarser level" % [label, far_part])
	if bal.has(far_part) and lod_mesh != null:
		var mmi := (arms._rest_3d_mmis[_key(FAR)] as Dictionary)[lod_mesh] as MultiMeshInstance3D
		check(mmi.multimesh.mesh == ModelLods.levels(lod_mesh)[0][0], "%s Balanced: the far region draws the mesh's level 1" % label)
	var near_cast := true
	var far_off := true
	for tag: String in bal:
		if not (bal[tag] is Array):
			continue
		var cast := int(bal[tag][1])
		if tag.begins_with(str(_key(NEAR)) + "|"):
			near_cast = near_cast and cast != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		elif cast != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			far_off = false
	check(near_cast, "%s Balanced: the NEAR chunk's arms still cast" % label)
	check(far_off, "%s Balanced: FAR chunks' arms cast no shadow" % label)
	check(int(bal["stick"]) == 0 and int(bal["rigs"]) == 36, "%s Balanced: no stick, 36 rig arms (%d, %d)" % [label, bal["stick"], bal["rigs"]])
	var basic_whole := true
	for tag: String in bal:
		if tag.ends_with("|basic"):
			basic_whole = basic_whole and bool(bal[tag][0])
	check(basic_whole, "%s Balanced: the placeholder arm's parts whole" % label)
	var census_bal := arms.rest_census()
	check(int(census_bal["tris"]) < int(census_full["tris"]), "%s Balanced: fewer triangles (%d vs %d)" % [label,
		census_bal["tris"], census_full["tris"]])
	check(int(census_bal["casters"]) < int(census_full["casters"]), "%s Balanced: fewer shadow casters (%d vs %d)" % [label,
		census_bal["casters"], census_full["casters"]])

	# Light: the very far chunk's 12 rig arms as the stick; the far one still models.
	set_level.call(2, false)
	_settle(arms, 400.0)
	var light := _snapshot(arms, rig)
	check(int(light["stick"]) == 13, "%s Light: the very far chunk's 13 arms (12 rig, a placeholder) rest as the stick (%d)" % [label, light["stick"]])
	check(int(light["rigs"]) == 24, "%s Light: 24 rig arms still models (%d)" % [label, light["rigs"]])
	check(light.has(far_part) and not bool(light[far_part][0]), "%s Light: the far region still at its level" % label)
	check(light.has(near_part) and bool(light[near_part][0]), "%s Light: the near region whole" % label)
	check(arms._rest_stick.has(VERY_FAR) and not arms._rest_stick.has(FAR), "%s Light: only the very far chunk is a stick chunk" % label)

	# Live arms whole: the stick and levels are only the resting arms'; a live arm's MultiMeshes keep the rig meshes.
	var live_whole := true
	for mmi: Variant in (arms._rigs[KINDS[1]] as Dictionary)["mmis"]:
		if mmi != null:
			live_whole = live_whole and meshes.has((mmi as MultiMeshInstance3D).multimesh.mesh)
	check(live_whole, "%s live arms' MultiMeshes draw the whole meshes" % label)

	# Back to Full: as before.
	set_level.call(0, false)
	_settle(arms, 500.0)
	check(_snapshot(arms, rig) == full, "%s back to Full: as first drawn" % label)
	print("%s census, 3 chunks (near/far/very far, 37 arms each): Full %s | Balanced %s" % [label, census_full, census_bal])
	arms.free()
	world.queue_free()


## (review fix) Walking: a 2.5-tile move every 3 frames (a new round wanted every 3 frames) over 400 chunks (per chunk:
## 400 level keys, and on Light 400 stick keys more), rounds of 17-34 frames; every key must still be looked at (a
## restart at every move never reached past the first 72): Balanced every far chunk's upper arm at its level, Light
## every one a stick chunk.
func _walking(rig: Dictionary) -> void:
	var protos := _protos()
	var world := StubWorld.new()
	root.add_child(world)
	var chunks: Array = []
	for y in 20:
		for x in range(40, 60):
			var c := Vector2i(x, y)
			var cv := StubChunk.new()
			cv.shadow_tier = 1
			world.chunks[c] = cv
			chunks.append(c)
	for i in chunks.size():
		_add(world, chunks[i], 20000 + i, 1, i)
	_view(world)
	var arms := _arms(world, protos, rig)
	var meshes: Array = rig["meshes"]
	var lod_mesh: Mesh = null
	for m: Variant in meshes:
		if m is Mesh and not ModelLods.levels(m).is_empty():
			lod_mesh = m
			break
	Arms.arm_lod = not force_old
	Arms.detail_override = 0
	_settle(arms, 3000.0)
	check(arms._rest_3d_mmis.size() == 400, "walking: 400 chunks' arms drawn (%d)" % arms._rest_3d_mmis.size())
	var walk := func(detail: int, frames: int, t0: float) -> void:
		Arms.detail_override = detail
		for f in frames:
			if f % 3 == 0:
				world.lod_at.x += 2.5 if (f / 3) % 2 == 0 else -2.5
			arms._rest_wait = 0.0
			_frame(arms, t0 + f * 0.01)
	walk.call(1, 180, 3100.0)
	var at_level := 0
	for k: Vector2i in arms._rest_3d_mmis:
		var lv: Dictionary = arms._rest_lod.get(k, {})
		if int(lv.get(lod_mesh, 0)) == ModelLods.levels(lod_mesh).size():
			at_level += 1
	check(at_level == 400, "walking, Balanced: every far chunk's upper arm at its coarsest level (%d of 400)" % at_level)
	walk.call(2, 360, 3500.0)
	check(arms._rest_stick.size() == 400, "walking, Light: every far chunk rests as the stick (%d of 400)" % arms._rest_stick.size())
	Arms.detail_override = 0
	arms.free()
	world.queue_free()


## A larger scene for the numbers: 2,000 arms of the rig over a 12 x 12 chunk square with the camera 40 tiles over its middle,
## the ring of 3 x 3 chunks round it NEAR, the rest FAR.
func _census(rig: Dictionary, name: String) -> void:
	var protos := _protos()
	var world := StubWorld.new()
	root.add_child(world)
	var chunks: Array = []
	for y in range(-6, 6):
		for x in range(-6, 6):
			var c := Vector2i(x, y)
			var cv := StubChunk.new()
			cv.shadow_tier = 2 if absi(x) <= 1 and absi(y) <= 1 else 1
			world.chunks[c] = cv
			chunks.append(c)
	for i in 2000:
		_add(world, chunks[i % chunks.size()], 10000 + i, 1, i / chunks.size())
	world.lod_at = Vector3(0.0, 40.0, 0.0)
	world.lod_per_tile = ModelLods.lod_threshold * 2.0 * tan(deg_to_rad(45.0) * 0.5) / 1080.0
	var arms := _arms(world, protos, rig)
	var rows := []
	for detail in [0, 1, 2]:
		Arms.detail_override = detail
		Arms.arm_lod = not force_old
		_settle(arms, 1000.0 + detail * 100.0)
		var c := arms.rest_census()
		rows.append(c)
		print("census 2,000 %s arms, 144 chunks, camera 40 over the middle, %s: 3D tris %d (instances %d, MultiMeshes %d), shadow casters %d casting %d tris, stick arms %d (%d tris)" % [name,
			["Full", "Balanced", "Light"][detail], c["tris"], c["instances"], c["mmis"], c["casters"], c["shadow_tris"], c["stick_arms"], c["stick_tris"]])
	check(int(rows[1]["tris"]) < int(rows[0]["tris"]) and int(rows[1]["shadow_tris"]) < int(rows[0]["shadow_tris"]),
		"census: Balanced draws and casts fewer triangles than Full")
	# Zoomed far out: the camera 250 tiles up, Full against Light (a tile there is 4-5 px: the stick).
	world.lod_at = Vector3(0.0, 250.0, 0.0)
	for detail in [0, 2]:
		Arms.detail_override = detail
		_settle(arms, 2000.0 + detail * 100.0)
		var c := arms.rest_census()
		print("census 2,000 %s arms, camera 250 up, %s: 3D tris %d (instances %d), shadow casters %d casting %d tris, stick arms %d (%d tris)" % [name,
			["Full", "Balanced", "Light"][detail], c["tris"], c["instances"], c["casters"], c["shadow_tris"], c["stick_arms"], c["stick_tris"]])
	arms.free()
	world.queue_free()
