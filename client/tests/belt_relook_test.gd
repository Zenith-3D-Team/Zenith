extends SceneTree
## --belt-draw-relook: a kind of item dressed, or first seen on a belt, used to make the next belt_items.gd
## job a full one (every slot of every kind written again: a frame of 60-95 ms at a busy base each time a
## kind's model came). On, only that kind's slots are written again. Three standing belts of three kinds
## and an empty fourth, then one kind relooked and a fourth kind arriving, each way: the records written by
## the next job. The GDScript job always; BeltDrawNative too when the loaded library reads the keys
## (has_relook), else that is reported and skipped.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_relook_test.gd

const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltRecords := preload("res://scripts/world/belt_records.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0


class LatJobState:
	var lanes := {}
	var arcs := {}
	var records := BeltRecords.new()
	var height := 0.16


func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _lane(key: int, length: int, ex: float, ey: float, en_x: float, en_y: float) -> Array:
	var mx := (ex + en_x) * 0.5
	var my := (ey + en_y) * 0.5
	return [key, 1, length, 8, roundi(ex * 256.0), roundi(ey * 256.0), roundi(mx * 256.0), roundi(my * 256.0),
		roundi(en_x * 256.0), roundi(en_y * 256.0), 0, 0]


func _feed(items: Node3D, k: int, extra: Dictionary) -> void:
	var m := {"t": "bs", "k": k, "p": 6, "w": 100, "fx": 0, "fy": 10 * 256, "fr": 40}
	m.merge(extra, true)
	items.handle(m)
	items._process(1.0 / 60.0)


func _items_of(u: int) -> Array:
	var sl: Array = []
	for i in 4:
		sl.append_array([u * 100 + i + 1, u, 16 + i * 64, 1])
	return sl


## Belts 1..4 each a dead end going east at y = 10 + u, four items of kind u on 1..3 (4 empty), run till they stand.
func _settle(items: Node3D, k0: int) -> int:
	var lm: Array = []
	var sl: Array = []
	for u: int in [1, 2, 3, 4]:
		lm.append_array(_lane(u * 8 + 1, 256, 2.0, 10.0 + u, 1.0, 10.0 + u))
		if u < 4:
			sl.append_array([u * 8 + 1, k0, 4])
			sl.append_array(_items_of(u))
	_feed(items, k0, {"lm": lm, "sl": sl})
	var k := k0 + 1
	for _t in 60:
		_feed(items, k, {})
		k += 1
	return k


func _run(on: bool, native: bool) -> Dictionary:
	BeltItems.Job.relook_on = on
	BeltItems.State.draw_native = native
	var items := BeltItems.new()
	root.add_child(items)
	items._sync = true
	items.watch_all = true
	var what := "relook %s, %s" % ["on" if on else "off", "native" if native else "GDScript"]
	check((items._state.draw != null) == native, "%s: the job runs where meant" % what)
	var k := _settle(items, 1000)
	for u in [1, 2, 3]:
		for i in 4:
			check(items.has_item(u * 100 + i + 1), "%s: item %d drawn" % [what, u * 100 + i + 1])
	# Standing: nothing written a job.
	var w0: int = items.stats["records_written"]
	for _t in 3:
		_feed(items, k, {})
		k += 1
	var standing: int = items.stats["records_written"] - w0
	# A kind relooked (as _dressed does when its model comes): the next job's records.
	w0 = items.stats["records_written"]
	items._known_ver += 1
	if on:
		items._relook[2] = true
	else:
		items._rewrite = true
	_feed(items, k, {})
	k += 1
	var relooked: int = items.stats["records_written"] - w0
	# A fourth kind arrives on the empty belt: the job that first sees it (its look unknown: nothing of it written),
	# the one after (its look known), and one more.
	w0 = items.stats["records_written"]
	var sl: Array = [4 * 8 + 1, k, 4]
	sl.append_array(_items_of(4))
	_feed(items, k, {"sl": sl})
	k += 1
	for _t in 12:  # (the read's tick is after the drawn clock: its items wait (later) till the clock reaches it)
		_feed(items, k, {})
		k += 1
	var arrived: int = items.stats["records_written"] - w0
	for i in 4:
		check(items.has_item(400 + i + 1), "%s: new kind's item %d drawn" % [what, 400 + i + 1])
	check(items._known.has(4), "%s: the new kind's look known" % what)
	items.queue_free()
	var r := {"standing": standing, "relooked": relooked, "arrived": arrived}
	print("%s: records written by the next job: standing %d, a kind relooked %d, a fourth kind arriving %d" % [what, standing, relooked, arrived])
	check(standing == 0, "%s: standing items write nothing (%d)" % [what, standing])
	# (Arriving: the new kind's 4 items are written as they come and again as they move or stop, 8 at most;
	# off, the 12 standing slots of the other kinds are written again too: compared in _initialize.)
	if on:
		check(relooked == 4, "%s: only the relooked kind's 4 slots written (%d)" % [what, relooked])
		check(arrived <= 8, "%s: a kind arriving writes its own records only (%d)" % [what, arrived])
	else:
		check(relooked == 12, "%s: every slot written again (%d)" % [what, relooked])
	return r


func _compare(native: bool) -> void:
	var r_on := _run(true, native)
	var r_off := _run(false, native)
	var d: int = int(r_off["arrived"]) - int(r_on["arrived"])
	check(d == 12, "%s: a kind arriving with relook off writes the other kinds' 12 slots again too (off - on = %d)" % ["native" if native else "GDScript", d])


## --scale=N [--scale-kinds=K] (a bench, not a check): N standing belts of 8 tiles with 32 items each, K kinds
## (30), then one kind relooked: the next job's records written, pages uploaded, the write and upload times
## and the frame, relook on against off.
func _scale(n: int, kinds: int, native: bool) -> void:
	for on in [true, false]:
		BeltItems.Job.relook_on = on
		BeltItems.State.draw_native = native
		var items := BeltItems.new()
		root.add_child(items)
		items._sync = true
		var lm: Array = []
		var sl: Array = []
		var per := 32  # items a lane of 8 tiles (length 2048), 0.25 tile apart
		for u in range(1, n + 1):
			var row := u % 64
			var col := u / 64
			lm.append_array(_lane(u * 8 + 1, 8 * 256, col * 10.0 + 9.0, 10.0 + row, col * 10.0 + 1.0, 10.0 + row))
			sl.append_array([u * 8 + 1, 1000, per])
			for i in per:
				sl.append_array([u * 100 + i + 1, u % kinds + 1, 16 + i * 64, 1])
		_feed(items, 1000, {"lm": lm, "sl": sl, "fr": 200})
		var k := 1001
		for _t in 60:
			_feed(items, k, {"fr": 200})
			k += 1
		var w0: int = items.stats["records_written"]
		var p0: int = items.stats["pages"]
		var wu0: int = items.stats["write_usec"]
		var uu0: int = items.stats["upload_usec"]
		var j0: int = items.stats["jobs"]
		items._known_ver += 1
		if on:
			items._relook[2] = true
		else:
			items._rewrite = true
		var t0 := Time.get_ticks_usec()
		_feed(items, k, {"fr": 200})
		var frame := (Time.get_ticks_usec() - t0) / 1000.0
		print("scale %d belts (%d items, %d kinds), relook %s, %s: the next job wrote %d records, %d pages uploaded, write %.2f ms, upload %.2f ms, the frame (job and apply, sync) %.2f ms (%d jobs)" % [
			n, items.count(), mini(n, kinds), "on" if on else "off", "native" if native else "GDScript",
			int(items.stats["records_written"]) - w0, int(items.stats["pages"]) - p0, (int(items.stats["write_usec"]) - wu0) / 1000.0,
			(int(items.stats["upload_usec"]) - uu0) / 1000.0, frame, int(items.stats["jobs"]) - j0])
		items.queue_free()


func _test_lattice_pile_relook() -> void:
	# Floating stacked circuits regression: writing a stack=4 standing lattice lane with CARD_PILE (0.07)
	# then updating with full=true and 3D model look (pile=0.035, lift.y=0.02) must rewrite upper pile
	# copies (j = 1..3) d[oc + 14] = 0.035 as well as slot 0's lift.y on both GDScript and C++ twins.
	NativeLibrary.ensure()
	var twins: Array = [["GDScript", false]]
	if ClassDB.class_exists(&"BeltLatticeNative"):
		twins.append(["native", true])
	var view := Rect2(-10.0, -10.0, 40.0, 40.0)
	var key := 9
	var meta := PackedInt32Array([BeltSim.STRAIGHT, 256, 8, 512, 256, 384, 256, 256, 256])
	var sl := PackedInt64Array()
	for i in 4:
		sl.append_array([100 + i, 1, i * 64, 4])
	for pair: Array in twins:
		var label: String = pair[0]
		var use_nat: bool = pair[1]
		var sim: Object = ClassDB.instantiate(&"BeltSimNative") if use_nat else BeltSim.new()
		sim.edge_mode = BeltSim.EDGE_STOP
		sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(512, 256), Vector2i(384, 256), Vector2i(256, 256), 0, 0)
		sim.load_lane(key, 100, sl)
		sim.step_to(100)
		var card_known := {1: [Vector3.ZERO, false, 0.07, 0]}
		var model_known := {1: [Vector3(0.0, 0.02, 0.0), true, 0.035, 1]}
		var lat: Object
		var pages1: Array
		var pages2: Array
		if use_nat:
			lat = ClassDB.instantiate(&"BeltLatticeNative")
			lat.set_sim(sim)
			lat.set_lane(key, meta, PackedFloat64Array())
			lat.note_read(key, 256, sl)
			lat.set_drawn_tick(100)
			var r1: Dictionary = lat.update(100, view, true, card_known, -1, false, false, 0.0, 0.16, true, true, true, true, true, true)
			pages1 = (r1.get("pages", {}) as Dictionary).get("pages", [])
			var r2: Dictionary = lat.update(100, view, true, model_known, -1, true, false, 0.0, 0.16, true, true, true, true, true, true)
			pages2 = (r2.get("pages", {}) as Dictionary).get("pages", [])
		else:
			lat = BeltLattice.new()
			var jst := LatJobState.new()
			jst.records.base = 0.0
			jst.lanes[key] = meta
			lat.note_read(key, 256, sl)
			lat.drawn_tick = 100
			var r1: Dictionary = lat.update(jst, sim, 100, view, true, card_known, -1, false, false)
			pages1 = (r1.get("pages", {}) as Dictionary).get("pages", [])
			var r2: Dictionary = lat.update(jst, sim, 100, view, true, model_known, -1, true, false)
			pages2 = (r2.get("pages", {}) as Dictionary).get("pages", [])
		check(not pages1.is_empty() and not pages2.is_empty(), "%s lattice pile relook produced pages before and after dress" % label)
		if not pages2.is_empty():
			var img: Image = pages2[0][1]
			var f := img.get_data().to_float32_array()
			# First 4 slots of stack=4 are k=0 copies j=0,1,2,3 (slot idx 0..3).
			var slot0_lift := f[10]
			var copy1_pile := f[1 * BeltRecords.FLOATS + 14]
			var copy3_pile := f[3 * BeltRecords.FLOATS + 14]
			check(is_equal_approx(slot0_lift, 0.02 + 0.006 * posmod(-(key * 8 + 1), 4)) or absf(slot0_lift - 0.02) < 0.025,
				"%s slot 0 lift updated after model dress (%.4f)" % [label, slot0_lift])
			check(is_equal_approx(copy1_pile, 0.035) and is_equal_approx(copy3_pile, 0.035),
				"%s upper pile copies updated pile_step 0.07 -> 0.035 (j1=%.4f, j3=%.4f)" % [label, copy1_pile, copy3_pile])


func _test_stand_edge_lat_hide() -> void:
	# Standing item at pos=0 on a closed East-exiting lattice lane sits on the exit boundary outside
	# _mark()'s lo=4.0 mask: its sim record must be HIDDEN while drawn in the lattice, and unhide when evicted.
	var was_park := BeltItems.Job.park_lat
	BeltItems.Job.park_lat = false
	for native: bool in [false, true]:
		BeltItems.State.draw_native = native
		var probe := BeltItems.State.new()
		if native and probe.draw == null:
			continue
		var items := BeltItems.new()
		root.add_child(items)
		items._sync = true
		items.watch_all = true
		var last_page: Array = [null]
		var tap := func(job: BeltItems.Job) -> void:
			var plist: Array = (job.pages.get("pages", []) as Array)
			for e: Array in plist:
				if int(e[0]) == 0:
					last_page[0] = e[1]
		items.debug_tap = tap
		var key := 9
		# Eastbound lane: exit (pos=0) at x=2.0, entry (pos=256) at x=1.0.
		var lm := _lane(key, 256, 2.0, 10.0, 1.0, 10.0)
		var sl := [key, 1000, 4]
		for i in 4:
			sl.append_array([900 + i, 1, i * 64, 1])
		_feed(items, 1000, {"lm": lm, "sl": sl})
		var k := 1001
		for _t in 20:
			_feed(items, k, {})
			k += 1
		var code_at := func(tx: float) -> float:
			var img := last_page[0] as Image
			if img == null:
				return 999.0
			var f := img.get_data().to_float32_array()
			for r in f.size() / BeltRecords.FLOATS:
				var o := r * BeltRecords.FLOATS
				if absf(f[o] - tx) < 0.01 and absf(f[o + 2] - 10.0) < 0.01 and f[o + 14] < 0.5:
					return f[o + 11]
			return 999.0
		var c_lat: float = code_at.call(2.0)
		var c_mid: float = code_at.call(1.75)
		check(items._state.lattice.has_drawn(), "stand_edge (%s): lane 9 is drawn in lattice" % ("native" if native else "GDScript"))
		check(c_lat < -0.5, "stand_edge (%s): pos=0 sim record on closed lattice lane is HIDDEN (code=%.2f, pos64 code=%.2f)" % [
			"native" if native else "GDScript", c_lat, c_mid])
		# Evict lane from lattice by opening a gap (FULL_MISS_K = 2 short reads, stepped past the clock lag).
		var short_sl := [key, k, 2, 900, 1, 0, 1, 902, 1, 128, 1]
		_feed(items, k, {"sl": short_sl})
		for t in range(1, 7):
			_feed(items, k + t, {})
		short_sl[1] = k + 7
		_feed(items, k + 7, {"sl": short_sl})
		for t in range(8, 20):
			_feed(items, k + t, {})
		var c_sim: float = code_at.call(2.0)
		check(not items._state.lattice.has_drawn() and c_sim >= -0.5 and c_sim < 1.0, "stand_edge (%s): pos=0 sim record unhides once lane leaves lattice (drawn=%s, code=%.2f)" % [
			"native" if native else "GDScript", str(items._state.lattice.has_drawn()), c_sim])
		items.queue_free()
	BeltItems.Job.park_lat = was_park


func _initialize() -> void:
	var was_cull := BeltItems.Job.view_cull
	var was_relook := BeltItems.Job.relook_on
	var was_native := BeltItems.State.draw_native
	BeltItems.Job.view_cull = false
	var scale_kinds := 30
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scale-kinds="):
			scale_kinds = maxi(1, int(a.substr(14)))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scale="):
			_scale(int(a.substr(8)), scale_kinds, false)
			quit(0)
			return
	_compare(false)
	BeltItems.State.draw_native = was_native
	var probe := BeltItems.State.new()
	if probe.draw != null and probe.draw.has_method("has_relook"):
		_compare(true)
	elif probe.draw != null:
		print("belt_relook_test: the loaded BeltDrawNative is from before --belt-draw-relook (no has_relook): native skipped, belt_items.gd gives it full jobs")
	else:
		print("belt_relook_test: no BeltDrawNative loaded: native skipped")
	_test_lattice_pile_relook()
	_test_stand_edge_lat_hide()
	BeltItems.Job.view_cull = was_cull
	BeltItems.Job.relook_on = was_relook
	BeltItems.State.draw_native = was_native
	print("belt_relook_test: %s" % ("PASS" if fails == 0 else "%d FAIL" % fails))
	quit(1 if fails > 0 else 0)
