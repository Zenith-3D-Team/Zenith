extends SceneTree
## Running spikes, part B (R&D run-spikes steps 4 and 6):
## - frame_budget.gd: a grant takes off the frame's other scripts' time already spent past their usual share
##   (--budget-spent=off: not), the floors and the reducing systems' raise staying; a slice's next item counted by
##   its typical cost (item_est, note_item, fits; --budget-predict=off: the clock alone).
## - item_models.gd: a pack's .glb item model read on a worker thread (ready() says no until it is in, then the
##   same mesh each time); mesh_for never waits for a read still running; --item-models-later=off reads at once.
##   Both ways (walk-t7): on Zenith's job pool (job_pool.gd) and on WorkerThreadPool (--job-pool=off), the same
##   meshes byte for byte; an overtaken read on the pool cancelled and freed by its drain.
## Run headless:
##   godot --headless --audio-driver Dummy --path client -s res://tests/spikes_b_test.gd
## Prints "SPIKES B FAILS: 0" when all pass; quits with 1 otherwise.

const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const ModelPacks := preload("res://scripts/world/model_packs.gd")
const TestEnv := preload("res://tests/test_env.gd")
const JobPool := preload("res://scripts/world/job_pool.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	TestEnv.isolate("spikes_b_test")
	_run.call_deferred()


func _run() -> void:
	_budget_spent()
	_budget_predict()
	_stream_joint()
	var ways := {}
	for way in ["off", "on"]:
		JobPool.set_mode(way)
		_clear_items()
		ways[way] = await _item_models_later(way)
	for item: String in ["iron-plate"]:
		var a: PackedByteArray = (ways["off"] as Dictionary).get(item, PackedByteArray())
		var b: PackedByteArray = (ways["on"] as Dictionary).get(item, PackedByteArray())
		_check(not a.is_empty() and a == b, "%s: the same mesh read on the job pool as on WorkerThreadPool (%d vs %d bytes)" % [item, a.size(), b.size()])
	JobPool.set_mode("on")
	print("SPIKES B FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)


## A grant in a fresh frame, the frame's other scripts having spent `other` µs so far (-1: the clock's).
func _grant_after(system: StringName, other: int, aware := true) -> int:
	FrameBudget.reset()
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 3000
	FrameBudget.spent_aware = aware
	FrameBudget.test_spent_other_usec = other
	return FrameBudget.grant(system)


func _budget_spent() -> void:
	var aware_was := FrameBudget.spent_aware
	var no_dead_was := FrameBudget.test_no_deadline
	var base := _grant_after(&"build", 0)
	var ema := int(FrameBudget._other_ema)
	var late := _grant_after(&"build", ema + 2000)
	_check(base > 3000 and late == base - 2000,
		"build's grant less the other scripts' time past their share: %d -> %d" % [base, late])
	var within := _grant_after(&"build", maxi(ema - 1000, 0))
	_check(within == base, "other scripts within their share take nothing off: %d vs %d" % [within, base])
	var off := _grant_after(&"build", ema + 2000, false)
	_check(off == base, "--budget-spent=off: as before (%d vs %d)" % [off, base])
	var floored := _grant_after(&"build", ema + 20000)
	_check(floored == int(FrameBudget.SYSTEMS[&"build"][2]), "the floor stays however late the frame is: %d" % floored)
	FrameBudget.reset()
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 3000
	FrameBudget.test_spent_other_usec = 30000
	FrameBudget.waiting(&"lods", 5)
	var lods := FrameBudget.grant(&"lods")
	_check(not FrameBudget.reduce_floors or lods >= int(FrameBudget.REDUCERS[&"lods"]),
		"the reducing systems' raise stays (lods %d)" % lods)
	var hyd := _grant_after(&"hydrate", 0)
	_check(FrameBudget.SYSTEMS.has(&"hydrate") and hyd > 0 and hyd <= int(FrameBudget.SYSTEMS[&"hydrate"][1]),
		"the disk cache's replay has a slice of its own: %d" % hyd)
	FrameBudget.spent_aware = aware_was
	FrameBudget.test_no_deadline = no_dead_was
	FrameBudget.reset()


func _budget_predict() -> void:
	var was := FrameBudget.predict
	FrameBudget.predict = true
	FrameBudget.reset()
	_check(FrameBudget.item_est(&"wires") == 0, "no estimate before any item")
	FrameBudget.note_item(&"wires", 1000)
	_check(FrameBudget.item_est(&"wires") == 1000, "the first item sets it")
	FrameBudget.note_item(&"wires", 3000)
	_check(FrameBudget.item_est(&"wires") == 2000, "a slower one raises it halfway at once: %d" % FrameBudget.item_est(&"wires"))
	FrameBudget.note_item(&"wires", 0)
	_check(FrameBudget.item_est(&"wires") == 1800, "a faster one lowers it slowly: %d" % FrameBudget.item_est(&"wires"))
	FrameBudget.note_item(&"messages", 5000, "chunk")
	_check(FrameBudget.item_est(&"messages", "chunk") == 5000 and FrameBudget.item_est(&"messages", "bs") == 0,
		"kinds within a system are apart (a chunk message's cost isn't a belt message's)")
	var now := Time.get_ticks_usec()
	_check(FrameBudget.fits(now, 1500, 0, 99999), "the first item of a slice always runs")
	_check(not FrameBudget.fits(now, 1500, 1, 2000), "a second that wouldn't fit waits")
	_check(FrameBudget.fits(now, 1500000, 1, 2000), "a second that fits runs")
	FrameBudget.predict = false
	_check(FrameBudget.item_est(&"wires") == 0, "--budget-predict=off: no estimate, the clock alone")
	FrameBudget.note_item(&"lanes", 5000)
	FrameBudget.predict = true
	_check(FrameBudget.item_est(&"lanes") == 0, "--budget-predict=off: nothing noted")
	FrameBudget.predict = was
	FrameBudget.reset()


## (--stream-joint) A frame where the bridge's messages ran first and used `msg_used` µs: the build's grant.
func _joint_build(msg_used: int, joint: bool, behind := false) -> int:
	FrameBudget.reset()
	FrameBudget.stream_joint = joint
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 0
	FrameBudget.test_spent_other_usec = 0
	FrameBudget.grant(&"messages")
	FrameBudget.spent(&"messages", msg_used, 0)
	FrameBudget.waiting(&"build", 5)
	return FrameBudget.grant(&"build", 1, behind)


func _stream_joint() -> void:
	var joint_was := FrameBudget.stream_joint
	var no_dead_was := FrameBudget.test_no_deadline
	var allowance := FrameBudget.JOINT_USEC
	var b_floor := int(FrameBudget.JOINT_FLOORS[&"build"])
	# The two together stay within the allowance whenever the first left more than the second's floor.
	for msg_used in [0, 500, 1000, 2000, 2500, 3000]:
		var g := _joint_build(msg_used, true)
		if msg_used == 0:
			_check(g == _joint_build(0, false), "nothing used by the messages: the build's grant as before (%d)" % g)
		elif allowance - msg_used >= b_floor:
			_check(g > 0 and msg_used + g <= allowance, "messages %d + build %d within the allowance %d" % [msg_used, g, allowance])
	var starved := _joint_build(3400, true)
	_check(starved == b_floor, "allowance used up: the build keeps its floor (%d)" % starved)
	_check(_joint_build(3400, false) > starved, "--stream-joint=off: the pool's grant as before (%d)" % _joint_build(3400, false))
	# What the build yields isn't taken by the lower systems in its place (far merging gets no more than without builds
	# waiting).
	var sums := {}
	for joint in [true, false]:
		var bg := _joint_build(3000, joint)
		FrameBudget.spent(&"build", bg, 5)
		FrameBudget.waiting(&"far_collect", 5)
		var fc := FrameBudget.grant(&"far_collect")
		sums[joint] = 3000 + bg + fc
	_check(int(sums[true]) <= allowance + int(FrameBudget.REDUCERS[&"far_collect"]) + FrameBudget.MIN_SLICE and int(sums[true]) < int(sums[false]),
		"what the build yields is not taken by far merging: messages + build + far collect %d (off %d)" % [sums[true], sums[false]])
	_check(_joint_build(3000, true, true) >= int(FrameBudget.SYSTEMS[&"build"][1]), "a catch-up (`behind`) is not clipped")
	# The other way round: builds first, the messages keep their floor and are never 0.
	FrameBudget.reset()
	FrameBudget.stream_joint = true
	FrameBudget.test_no_deadline = true
	FrameBudget.test_other_usec = 0
	FrameBudget.test_spent_other_usec = 0
	FrameBudget.grant(&"build")
	FrameBudget.spent(&"build", 5000, 3)
	var m := FrameBudget.grant(&"messages")
	_check(m == int(FrameBudget.JOINT_FLOORS[&"messages"]), "builds first used it all: messages keep their floor (%d)" % m)
	_check(FrameBudget.grant(&"messages", 1, true) >= int(FrameBudget.SYSTEMS[&"messages"][1]), "messages behind: their whole slice")
	# Systems outside the pair (belts' far icons, levels of detail) are not clipped.
	FrameBudget.waiting(&"lanes", 3)
	var lanes_on := FrameBudget.grant(&"lanes")
	FrameBudget.stream_joint = false
	_check(lanes_on > 0 and lanes_on == FrameBudget.grant(&"lanes"), "the belts' far icons not clipped (%d)" % lanes_on)
	# Deferring a new build: only when clipped and it won't fit, never more than STARVE_FRAMES in a row.
	_joint_build(3400, true)
	var now := Time.get_ticks_usec()
	_check(not FrameBudget.joint_defer(&"build", now, 500, 100), "a build that fits goes")
	var defers := 0
	for i in FrameBudget.STARVE_FRAMES + 5:
		if FrameBudget.joint_defer(&"build", now, 500, 3000):
			defers += 1
		else:
			break
	_check(defers == FrameBudget.STARVE_FRAMES, "deferred at most %d frames in a row (%d)" % [FrameBudget.STARVE_FRAMES, defers])
	_joint_build(0, true)
	_check(not FrameBudget.joint_defer(&"build", now, 500, 3000), "not clipped: never deferred")
	FrameBudget.stream_joint = false
	_joint_build(3400, false)
	_check(not FrameBudget.joint_defer(&"build", now, 500, 3000), "--stream-joint=off: never deferred")
	# The character's own `me`, priority, live and belt messages are drained before the budgeted loop asks for its
	# grant, so nothing here can hold them.
	var src := FileAccess.get_file_as_string("res://scripts/net/bridge.gd")
	var body := src.substr(src.find("func _drain() -> void:"))
	# (--budget-fast-drain rolls pre_grant upfront before accounting fast_usec; match the budgeted loop grant.)
	var at_grant := body.find("limit = FrameBudget.grant(&\"messages\"")
	for lane in ["_drain_fast(_me_waiting", "_drain_fast(_prio_waiting", "_drain_live()", "_drain_belts()"]:
		var at := body.find(lane)
		_check(at >= 0 and at_grant > 0 and at < at_grant, "%s runs before the budgeted messages' grant" % lane)
	FrameBudget.stream_joint = joint_was
	FrameBudget.test_no_deadline = no_dead_was
	FrameBudget.reset()


## A pack folder with a .glb item model (Placeholders' iron and copper plates, copied as files).
func _pack_dir() -> String:
	var pdir := ProjectSettings.globalize_path("user://spikes-b-packs")
	var items := pdir.path_join("ItemPack").path_join("items")
	DirAccess.make_dir_recursive_absolute(items)
	for name in ["iron-plate", "copper-plate", "iron-gear-wheel"]:
		var bytes := FileAccess.get_file_as_bytes("res://assets/models/packs/placeholders/items/%s.glb" % name)
		var f := FileAccess.open(items.path_join(name + ".glb"), FileAccess.WRITE)
		f.store_buffer(bytes)
		f.close()
	return pdir


func _wait_ready(item: String) -> bool:
	for i in 600:
		if ItemModels.ready(item):
			return true
		await process_frame
	return false


## Item models' cache emptied (each way reads its own).
func _clear_items() -> void:
	ItemModels.wait_all()
	ItemModels._cache.clear()
	ItemModels._paths.clear()
	ItemModels._pbrs.clear()
	ItemModels._all_ready.clear()


## A mesh as bytes: its surfaces' arrays (the kept CPU copies), formats and materials' stored settings (textures
## by their pictures' bytes), so two reads of one file compare equal.
func _mesh_bytes(mesh: Mesh) -> PackedByteArray:
	if mesh == null:
		return PackedByteArray()
	var out: Array = [mesh.get_surface_count(), mesh.get_aabb()]
	for i in mesh.get_surface_count():
		out.append(ItemModels._peek(mesh, i))
		out.append((mesh as ArrayMesh).surface_get_format(i) if mesh is ArrayMesh else 0)
		out.append(_material_values(mesh.surface_get_material(i)))
	for key: StringName in mesh.get_meta_list():
		out.append(str(key))
	return var_to_bytes(out)


func _material_values(m: Material) -> Array:
	if m == null:
		return []
	var out: Array = [m.get_class()]
	for p: Dictionary in m.get_property_list():
		if not (int(p["usage"]) & PROPERTY_USAGE_STORAGE) or str(p["name"]) in ["resource_path", "resource_scene_unique_id"]:
			continue
		var v: Variant = m.get(str(p["name"]))
		if v is Texture2D:
			var img := (v as Texture2D).get_image()
			v = [v.get_class(), img.get_data() if img != null else PackedByteArray()]
		elif v is Material:
			v = _material_values(v as Material)
		elif v is Object:
			v = (v as Object).get_class()
		out.append([str(p["name"]), v])
	return out


## Returns item -> _mesh_bytes of the models read later, for the both-ways comparison.
func _item_models_later(way: String) -> Dictionary:
	var got := {}
	_check(JobPool.native() == (way != "off"), "%s: reads on %s" % [way, "the job pool" if way != "off" else "WorkerThreadPool"])
	var later_was := ItemModels.later
	var pdir := _pack_dir()
	ModelPacks.configure(pdir, ["dir:ItemPack"], [])
	ModelPacks.wait()
	var path := ModelPacks.item_model_path("iron-plate")
	_check(path.begins_with(pdir), "the test pack draws the iron plate: %s" % path)
	ItemModels.later = true
	var reads := ItemModels.reads_later
	_check(not ItemModels.ready("iron-plate"), "a .glb not read yet: not ready, its read started")
	_check(ItemModels._jobs.has("iron-plate"), "one read on a worker")
	if JobPool.native():
		_check(JobPool.pending() >= 1, "the read is on the job pool, not WorkerThreadPool")
	ItemModels.ready("iron-plate")
	# (A quick read may be in by the second ask: taken in then, counted once, no second read started.)
	_check(ItemModels._jobs.size() == 1 or (ItemModels._jobs.is_empty() and ItemModels.reads_later == reads + 1),
		"asked again: still one read (or that one read already in)")
	_check(await _wait_ready("iron-plate"), "the read ends and it is ready")
	var mesh := ItemModels.mesh_for("iron-plate")
	_check(mesh != null and mesh.get_surface_count() > 0, "its mesh from the worker's read")
	got["iron-plate"] = _mesh_bytes(mesh)
	_check(ItemModels.reads_later == reads + 1 and ItemModels._jobs.is_empty(), "counted, nothing left waiting")
	_check(is_same(ItemModels.mesh_for("iron-plate"), mesh) and ItemModels.ready("iron-plate"), "cached: the same mesh after")
	var direct := ItemModels.read(path)
	_check(direct != null and direct.get_surface_count() == mesh.get_surface_count()
		and direct.get_aabb().is_equal_approx(mesh.get_aabb()), "the same model as a read on the main thread")
	_check(_mesh_bytes(direct) == got["iron-plate"], "%s: byte for byte the same as a read on the main thread" % way)
	# mesh_for while a read still runs: read here, not waited for; the worker's result dropped when it ends.
	_check(not ItemModels.ready("copper-plate"), "copper plate: its read started")
	var now_mesh := ItemModels.mesh_for("copper-plate")
	_check(now_mesh != null and not ItemModels._jobs.has("copper-plate"), "mesh_for during a read answers at once")
	_check(await _wait_ready("copper-plate") and is_same(ItemModels.mesh_for("copper-plate"), now_mesh),
		"the worker's read, once ended, doesn't replace the one in use")
	for i in 600:
		ItemModels.ready("copper-plate")
		if ItemModels._orphans.is_empty():
			break
		await process_frame
	_check(ItemModels._orphans.is_empty(), "an overtaken read's task is waited for once it ends")
	if JobPool.native():
		for i in 600:
			JobPool.pump()
			if JobPool.pending() == 0:
				break
			await process_frame
		_check(JobPool.pending() == 0, "on the job pool: the overtaken read cancelled, freed by the drain (%d left)" % JobPool.pending())
	# A finished read nobody claimed (the usual case at game end and quit): wait_all lets it go at once.
	if JobPool.native():
		_check(not ItemModels.ready("iron-gear-wheel"), "gear wheel: its read started")
		var job_id := int((ItemModels._jobs.get("iron-gear-wheel", [-1]) as Array)[0])
		for i in 600:
			if JobPool.is_done(job_id):
				break
			await process_frame
		_check(JobPool.is_done(job_id), "the gear wheel's read finished, unclaimed")
		var t_wait := Time.get_ticks_msec()
		ItemModels.wait_all()
		var took := Time.get_ticks_msec() - t_wait
		_check(took < 1000 and JobPool.pending() == 0 and ItemModels._jobs.is_empty(),
			"wait_all with a finished unclaimed read: let go at once (%d ms, %d left on the pool)" % [took, JobPool.pending()])
		_check(not ItemModels._cache.has("iron-gear-wheel"), "its result dropped, read again when asked")
	# --item-models-later=off: at once.
	ItemModels.later = false
	_check(ItemModels.ready("iron-gear-wheel") and ItemModels._jobs.is_empty(), "--item-models-later=off: read at once")
	_check(ItemModels.mesh_for("iron-gear-wheel") != null, "--item-models-later=off: its mesh there")
	# Zenith's own imported scenes stay on the main thread (ResourceLoader).
	_check(ItemModels._main_only("res://assets/models/packs/placeholders/items/iron-plate.glb", false),
		"an imported res:// scene is read on the main thread only")
	ItemModels.later = later_was
	ModelPacks.configure("", [], [])
	ModelPacks.wait()
	return got
