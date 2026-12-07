extends SceneTree
## --movers-dress-new and --movers-build-new (movers.gd): a burst of new movers whose model is already loaded
## (a join's first `mv` with every robot of the base, a big base coming into view) in three movers layers fed
## the same `mv` message: Off makes and dresses every new mover as its record is read (what
## --movers-dress-new=all --movers-build-new=all gives), Dress makes them all but dresses within dress_usec a
## frame, Build keeps the records past the budget and makes and dresses them over the frames after. Measures
## each layer's longest frame (the `mv` handled, or a frame of _process_movers) and checks all three end with
## every mover made and dressed and the same counts, through later `mv` frames (a pending unit counts as
## seen). Headless; the robots' and the car's models load as the game's do (ModelLibrary), so the first
## frames wait for them.
##
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/mover_burst_perf_test.gd

const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")

const ROBOTS := 1500
const CARS := 20
const WAIT_MAX := 900
const SETTLE_MAX := 600


class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}

	func rail_height(_point: Vector2, was: float) -> float:
		return was


var world: StubWorld
var protos: ProtoDB
var warm_layer
var on_layer
var off_layer
var build_layer
var presize_layer
var presize_handle := 0
var presize_longest := 0
var presize_frames := 0
var presize_worst_at := ""
var wait_frames := 0
var phase := 0
var settle_frames := 0
var fails := 0
var off_handle := 0
var on_handle := 0
var on_longest := 0
var on_total := 0
var on_frames := 0
var build_handle := 0
var build_longest := 0
var build_total := 0
var build_frames := 0
var build_worst_at := ""


func _initialize() -> void:
	ModelLibrary.configure_from_command_line()
	protos = ProtoDB.new()
	var names := ["logistic-robot", "construction-robot", "car"]
	for i in names.size():
		var p := ProtoDB.EntityProto.new()
		p.id = i + 1
		p.name = names[i]
		p.type = names[i]
		protos.entities[p.id] = p
	world = StubWorld.new()
	root.add_child(world)
	warm_layer = _layer("Warm", false)
	warm_layer.handle({"t": "mv", "k": 100, "p": 2, "l": [[1, 1, 256, 256, 0], [2, 2, 512, 512, 0], [3, 3, 1024, 1024, 250]]})
	process_frame.connect(_frame)


func _layer(n: String, budget: bool, build := false, presize := false) -> Node:
	var l: Node = Movers.new()
	l.name = n
	l.protos = protos
	l.world = world
	l.dress_new_budget = budget
	l.build_new_budget = build
	l.presize = presize
	root.add_child(l)
	l.set_process(false)
	return l


func _burst(tick: int) -> Dictionary:
	var list: Array = []
	for i in ROBOTS:
		var unit := 1000 + i
		list.append([unit, 1 + (i % 2), (i % 40) * 256 + 128, (i / 40) * 256 + 128, (i * 37) % 1000])
	for i in CARS:
		list.append([5000 + i, 3, i * 512, -2048, (i * 53) % 1000])
	return {"t": "mv", "k": tick, "p": 2, "l": list}


func _frame() -> void:
	ModelLibrary.poll()
	var delta := 1.0 / 60.0
	if phase == 0:
		warm_layer._process_movers(delta)
		wait_frames += 1
		if warm_layer._waiting.is_empty() and wait_frames > 10:
			phase = 1
			print("mover_burst_perf_test: models ready after %d frames" % wait_frames)
		elif wait_frames > WAIT_MAX:
			print("mover_burst_perf_test: SKIPPED, the models did not load in %d frames (%d waiting)" % [wait_frames, warm_layer._waiting.size()])
			quit(0)
		return
	if phase == 1:
		# What a new mover costs before any dressing: its Mover, and its node made and put in the tree.
		var probe := Node3D.new()
		root.add_child(probe)
		var tm := Time.get_ticks_usec()
		var keep: Array = []
		for i in 1000:
			keep.append(Movers.Mover.new())
		var mover_us := Time.get_ticks_usec() - tm
		tm = Time.get_ticks_usec()
		for i in 1000:
			var nd := Node3D.new()
			nd.position = Vector3(i, 0.0, i)
			probe.add_child(nd)
		var node_us := Time.get_ticks_usec() - tm
		print("mover_burst_perf_test: 1000 Mover.new %d us, 1000 Node3D made and added %d us" % [mover_us, node_us])
		var parts := {"protos.entity": 0, "ModelLibrary.ready": 0, "ModelLibrary.mesh_for": 0, "flying_height": 0, "VehicleLights.has": 0, "mover_model": 0}
		var Visuals = load("res://scripts/world/visuals.gd")
		var VehicleLights = load("res://scripts/world/vehicle_lights.gd")
		for i in 1000:
			tm = Time.get_ticks_usec()
			var pr = protos.entity(1)
			parts["protos.entity"] += Time.get_ticks_usec() - tm
			tm = Time.get_ticks_usec()
			var rd := ModelLibrary.ready("logistic-robot")
			parts["ModelLibrary.ready"] += Time.get_ticks_usec() - tm
			tm = Time.get_ticks_usec()
			var mf := ModelLibrary.mesh_for("logistic-robot")
			parts["ModelLibrary.mesh_for"] += Time.get_ticks_usec() - tm
			tm = Time.get_ticks_usec()
			var fh = Visuals.flying_height("logistic-robot")
			parts["flying_height"] += Time.get_ticks_usec() - tm
			tm = Time.get_ticks_usec()
			var vl = VehicleLights.has("logistic-robot")
			parts["VehicleLights.has"] += Time.get_ticks_usec() - tm
			tm = Time.get_ticks_usec()
			var mm = ModelLibrary.mover_model("logistic-robot")
			parts["mover_model"] += Time.get_ticks_usec() - tm
		print("mover_burst_perf_test: per 1000 calls: %s" % [parts])
		# The first robot of a layer: its swarm batch made (the one-off part of any burst's frame), then one more.
		var first_layer := _layer("First", false)
		tm = Time.get_ticks_usec()
		first_layer.handle({"t": "mv", "k": 150, "p": 2, "l": [[1, 1, 256, 256, 0]]})
		var first_us := Time.get_ticks_usec() - tm
		tm = Time.get_ticks_usec()
		first_layer.handle({"t": "mv", "k": 150, "p": 2, "l": [[2, 1, 512, 256, 0]]})
		var second_us := Time.get_ticks_usec() - tm
		print("mover_burst_perf_test: a layer's first robot %d us (its batch made), the second %d us" % [first_us, second_us])
		probe.queue_free()
		# Both layers take the same burst; its frame is measured (the old layer's whole cost is this frame).
		off_layer = _layer("Off", false)
		on_layer = _layer("Dress", true)
		build_layer = _layer("Build", true, true)
		presize_layer = _layer("Presize", true, true, true)
		var msg := _burst(200)
		var t0 := Time.get_ticks_usec()
		off_layer.handle(msg.duplicate(true))
		off_handle = Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		on_layer.handle(msg.duplicate(true))
		on_handle = Time.get_ticks_usec() - t0
		on_longest = on_handle
		on_total = on_handle
		t0 = Time.get_ticks_usec()
		build_layer.handle(msg.duplicate(true))
		build_handle = Time.get_ticks_usec() - t0
		build_longest = build_handle
		build_total = build_handle
		t0 = Time.get_ticks_usec()
		presize_layer.handle(msg.duplicate(true))
		presize_handle = Time.get_ticks_usec() - t0
		presize_longest = presize_handle
		print("mover_burst_perf_test: the same burst with the stores pre-sized: mv frame %d us" % presize_handle)
		print("mover_burst_perf_test: burst of %d robots + %d cars: dress-all frame %d us, dress-budget frame %d us (%d put off), build-budget frame %d us (%d kept as records)" % [
			ROBOTS, CARS, off_handle, on_handle, on_layer.dress_deferred, build_handle, build_layer.build_deferred])
		phase = 2
		return
	if phase == 2:
		# The frames after: the budgeted layer dresses the rest within dress_usec a frame.
		var t0 := Time.get_ticks_usec()
		if on_layer.waiting() > 0:
			on_layer._process_movers(delta)
			var spent := Time.get_ticks_usec() - t0
			on_total += spent
			on_frames += 1
			on_longest = maxi(on_longest, spent)
		if build_layer.waiting() > 0:
			# (The worst frames seen are the growth steps: the robot batches' MultiMesh instance_count and the
			# records texture doubling, 10-35 ms once each at 128, 256... robots; the dress-all frame hides them.)
			t0 = Time.get_ticks_usec()
			var pend_before: int = build_layer._pending.size()
			build_layer._process_movers(delta)
			var bspent := Time.get_ticks_usec() - t0
			build_total += bspent
			build_frames += 1
			if bspent > build_longest:
				build_longest = bspent
				build_worst_at = "frame %d: %d made, %d pending, %d to dress, %d robots drawn, %d movers" % [
					settle_frames, pend_before - build_layer._pending.size(), build_layer._pending.size(), build_layer._to_dress.size(), build_layer.robots.count(), build_layer.count()]
		if presize_layer.waiting() > 0:
			t0 = Time.get_ticks_usec()
			var p_before: int = presize_layer._pending.size()
			presize_layer._process_movers(delta)
			var pspent := Time.get_ticks_usec() - t0
			presize_frames += 1
			if pspent > presize_longest:
				presize_longest = pspent
				presize_worst_at = "frame %d: %d made, %d robots drawn" % [settle_frames, p_before - presize_layer._pending.size(), presize_layer.robots.count()]
		off_layer._process_movers(delta)
		settle_frames += 1
		# Meanwhile the `mv` frames go on, nobody moving: the pending units must stay (seen) in every layer.
		if settle_frames % 4 == 0:
			var again := _burst(200 + settle_frames / 2)
			off_layer.handle(again.duplicate(true))
			on_layer.handle(again.duplicate(true))
			build_layer.handle(again.duplicate(true))
			presize_layer.handle(again.duplicate(true))
		if on_layer.waiting() == 0 and build_layer.waiting() == 0 and presize_layer.waiting() == 0:
			phase = 3
		elif settle_frames > SETTLE_MAX:
			_fail("still waiting after %d frames: dress layer %d, build layer %d" % [settle_frames, on_layer.waiting(), build_layer.waiting()])
			phase = 3
		return
	if phase == 3:
		# A second `mv` frame boundary: nobody missing, the put-off movers counted as seen.
		# Also what a steady `mv` tick costs once every mover exists: one where nothing moved (the early
		# return) and one where every mover moved a tile (the history path), on the dress-all layer.
		var k0 := 200 + settle_frames / 2 + 2
		var msg := _burst(k0)
		var tm := Time.get_ticks_usec()
		off_layer.handle(msg.duplicate(true))
		var same_us := Time.get_ticks_usec() - tm
		on_layer.handle(msg.duplicate(true))
		build_layer.handle(msg.duplicate(true))
		presize_layer.handle(msg.duplicate(true))
		var moved := _burst(k0 + 2)
		for rec: Array in moved["l"]:
			rec[2] = int(rec[2]) + 256
		tm = Time.get_ticks_usec()
		off_layer.handle(moved.duplicate(true))
		var moved_us := Time.get_ticks_usec() - tm
		on_layer.handle(moved.duplicate(true))
		build_layer.handle(moved.duplicate(true))
		presize_layer.handle(moved.duplicate(true))
		print("mover_burst_perf_test: a steady `mv` tick of %d movers: nothing moved %d us, all moved %d us" % [ROBOTS + CARS, same_us, moved_us])
		# Of which the record written (MoverRecords.write, what a moved GPU-drawn mover costs past _update):
		var rec = off_layer.records
		var spots: Array[Vector3] = [Vector3(1, 0, 1), Vector3(2, 0, 1), Vector3(3, 0, 1), Vector3(4, 0, 1)]
		var ticks: Array[float] = [190.0, 194.0, 198.0, 202.0]
		tm = Time.get_ticks_usec()
		for i in ROBOTS:
			rec.write(0, spots, ticks, 0, 1.0, 3.0, 0.0, 204.0, 4.0, 2.0, 2.0, 4.0, 0.1, 0.0, 0.5, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0)
		var write_us := Time.get_ticks_usec() - tm
		tm = Time.get_ticks_usec()
		for i in ROBOTS:
			rec.yaw_at(0, 204.0)
			rec.lag_at(0, 204.0)
			rec.robot_carry(0)
		var read_us := Time.get_ticks_usec() - tm
		print("mover_burst_perf_test: %d MoverRecords.write %d us, %d yaw_at + lag_at + robot_carry %d us" % [ROBOTS, write_us, ROBOTS, read_us])
		off_layer.handle({"t": "mv", "k": k0 + 4, "p": 2, "l": []})
		on_layer.handle({"t": "mv", "k": k0 + 4, "p": 2, "l": []})
		build_layer.handle({"t": "mv", "k": k0 + 4, "p": 2, "l": []})
		presize_layer.handle({"t": "mv", "k": k0 + 4, "p": 2, "l": []})
		_finish()


func _finish() -> void:
	var n := ROBOTS + CARS
	print("mover_burst_perf_test: dress-budget layer dressed the rest over %d frames, longest frame %d us (dress-all: %d us), total %d us, dress_usec %d" % [
		on_frames, on_longest, off_handle, on_total, Movers.dress_usec])
	print("mover_burst_perf_test: build-budget layer made and dressed the rest over %d frames, longest frame %d us (%s), total %d us" % [
		build_frames, build_longest, build_worst_at, build_total])
	print("mover_burst_perf_test: pre-sized layer made and dressed the rest over %d frames, longest frame %d us (%s) vs %d us without pre-sizing" % [
		presize_frames, presize_longest, presize_worst_at, build_longest])
	for l in [off_layer, on_layer, build_layer, presize_layer]:
		if l.count() != n:
			_fail("%s: count %d, wanted %d" % [l.name, l.count(), n])
		if l.waiting() != 0:
			_fail("%s: %d waiting after the burst settled" % [l.name, l.waiting()])
		if l.robots.count() != off_layer.robots.count() or l._node_movers.size() != off_layer._node_movers.size():
			_fail("%s: robots drawn %d / node movers %d, dress-all %d / %d" % [l.name, l.robots.count(), l._node_movers.size(), off_layer.robots.count(), off_layer._node_movers.size()])
	if on_layer.dress_deferred == 0:
		_fail("the dress-budget layer put nothing off (dress_usec %d, the burst took %d us)" % [Movers.dress_usec, off_handle])
	if build_layer.build_deferred == 0:
		_fail("the build-budget layer kept nothing as records")
	# Nominal (unloaded): dress-all 110-150 ms, dress-budget 46-54 (the records read into Movers), build-budget
	# 5-7 ms for the `mv` and under 10 for the frames after; the margins below leave room for a loaded PC.
	if off_handle > 4 * Movers.dress_usec:
		if on_longest > off_handle * 0.7:
			_fail("the dress-budget layer's longest frame %d us is not under 0.7 of the dress-all frame %d us" % [on_longest, off_handle])
		if build_longest > on_longest / 2:
			_fail("the build-budget layer's longest frame %d us is not under half the dress-budget layer's %d us" % [build_longest, on_longest])
	if fails == 0:
		print("mover_burst_perf_test: PASS")
		quit(0)
	else:
		print("mover_burst_perf_test: FAIL (%d)" % fails)
		quit(1)


func _fail(what: String) -> void:
	fails += 1
	print("mover_burst_perf_test: FAIL %s" % what)
