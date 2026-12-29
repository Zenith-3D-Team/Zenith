extends SceneTree
## P6b (perf audit): the message-decode and mover-ingest pieces moved to C++, each against its GDScript twin
## on the same inputs, byte for byte:
##   WireDecodeNative.chart_pixels / tiles_from_runs  vs MessageDecode.chart_image_gd / tiles_from_runs_gd
##       (random and mutated palettes, indexes and runs: Array of ints/floats/other, packed lists)
##   MoversNative.mv_unpack / rb_units                vs the GDScript walks of movers.gd
##   Bridge._reorder_direct                           vs _reorder_in (same result, same side effects)
##   Movers layers fed the same `mv` / `rb` messages: GDScript ingest (--native-movers-ingest=off), native ingest,
##       and native + the _update_sim budget (records waiting in the queue, drained frame by frame): the same
##       movers, the same state, field for field.
## Prints per-message times before / after and the worst `rb` frame of a robot burst with and without the budget.
## Exits 1 at a difference; skips (exit 0) when the extension isn't loaded.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/movers_ingest_native_test.gd

const MessageDecode := preload("res://scripts/net/message_decode.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const BridgeScript := preload("res://scripts/net/bridge.gd")

class StubWorld extends Node3D:
	signal entities_changed(chunk: Vector2i)
	var entities := {}
	var chunks := {}

	func rail_height(_point: Vector2, was: float) -> float:
		return was


class StubFog extends Node3D:
	var exploration_revision := -1

	func hiding() -> bool:
		return true

	func seen(point: Vector2) -> bool:
		return point.x >= 0.0


class StubNat extends RefCounted:
	var result: Array = []

	func mv_ingest(_a: Variant, _b: Variant, _c: Variant, _d: Variant, _e: Variant, _f: Variant, _g: Variant, _h: Variant,
			_i: Variant, _j: Variant, _k: Variant, _l: Variant, _m: Variant, _n: Variant, _o: Variant, _p: Variant) -> Array:
		return result


var rng := RandomNumberGenerator.new()
var fails := 0
var checks := 0


func _initialize() -> void:
	rng.seed = 20261206
	if not NativeLibrary.ensure() or not ClassDB.class_exists("WireDecodeNative") or not ClassDB.class_exists("MoversNative"):
		print("movers_ingest_native_test: native library not loaded, skipped")
		quit(0)
		return
	if not ClassDB.class_has_method("WireDecodeNative", "chart_pixels") or not ClassDB.class_has_method("MoversNative", "mv_unpack"):
		print("FAIL: old DLL (no chart_pixels / mv_unpack)")
		quit(1)
		return
	_decode_parity()
	_ingest_parity()
	_reorder_parity()
	_layers_parity()
	_fog_parity()
	print("movers_ingest_native_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _fail(what: String) -> void:
	fails += 1
	if fails <= 12:
		print("DIFF: ", what)


func _num(allow_odd: bool) -> Variant:
	var r := rng.randi() % 10
	if r < 5:
		return rng.randi_range(0, 255)
	if r < 7:
		return float(rng.randi_range(0, 300)) + (0.5 if rng.randf() < 0.5 else 0.0)
	if r == 7:
		return -rng.randi_range(1, 5)
	if allow_odd and r == 8:
		return rng.randi_range(256, 70000)
	return rng.randi_range(0, 3)


func _chart_case() -> Array:
	var n: int = [1, 2, 8, 32][rng.randi() % 4]
	var pal: Array = []
	for k in rng.randi_range(0, 12):
		var r := rng.randi() % 8
		if r == 0:
			pal.append([_num(true)])  # short row: unknown
		elif r == 1:
			pal.append(0)  # not a row
		elif r == 2:
			pal.append([_num(true), _num(true), _num(true), _num(true)])
		else:
			pal.append([_num(true), _num(true), _num(true)])
	var px: Array = []
	for i in n * n:
		px.append(rng.randi_range(-1, pal.size() + 1) if rng.randf() < 0.9 else float(rng.randi_range(0, 4)) + 0.5)
	return [n, pal, px]


func _runs_case() -> Variant:
	var out: Array = []
	var cells := 0
	while cells < 1100 and rng.randf() < 0.97:
		var id: Variant = _num(true)
		var count: Variant = rng.randi_range(0, 300) if rng.randf() < 0.85 else _num(true)
		out.append(id)
		out.append(count)
		cells += int(count)
	if rng.randf() < 0.2 and not out.is_empty():
		out.pop_back()  # odd length
	var kind := rng.randi() % 3
	if kind == 1:
		var p := PackedInt32Array()
		for v in out:
			p.append(int(v))
		return p
	if kind == 2:
		var p64 := PackedInt64Array()
		for v in out:
			p64.append(int(v))
		return p64
	return out


func _decode_parity() -> void:
	var nat: RefCounted = ClassDB.instantiate("WireDecodeNative")
	for i in 600:
		var c := _chart_case()
		var a: Image = MessageDecode.chart_image_gd(c[0], c[1], c[2])
		var bytes: PackedByteArray = nat.chart_pixels(c[0], c[1], c[2])
		var b := Image.create_from_data(c[0], c[0], false, Image.FORMAT_RGB8, bytes)
		checks += 1
		if a.get_data() != b.get_data():
			_fail("chart_image case %d n=%d" % [i, c[0]])
	for i in 1500:
		var rle: Variant = _runs_case()
		checks += 1
		if MessageDecode.tiles_from_runs_gd(rle) != nat.tiles_from_runs(rle):
			_fail("tiles_from_runs case %d %s" % [i, str(rle).substr(0, 80)])
	# The public entry points go native by default and GDScript with the switch off.
	var c0 := _chart_case()
	checks += 1
	if MessageDecode.chart_image(c0[0], c0[1], c0[2]).get_data() != MessageDecode.chart_image_gd(c0[0], c0[1], c0[2]).get_data():
		_fail("chart_image entry")
	MessageDecode.msg_native_enabled = false
	var rr: Variant = _runs_case()
	checks += 1
	if MessageDecode.tiles_from_runs(rr) != MessageDecode.tiles_from_runs_gd(rr):
		_fail("tiles_from_runs switch off")
	MessageDecode.msg_native_enabled = true
	# Times: a full 32 x 32 chart (1,024 pixels) and a 40-run chunk.
	var big_pal: Array = []
	for k in 40:
		big_pal.append([k * 5, 255 - k * 5, k])
	var big_px: Array = []
	for i in 1024:
		big_px.append(i % 40)
	var runs: Array = []
	for i in 40:
		runs.append(i)
		runs.append(25 if i < 39 else 49)
	var n_rep := 300
	var t0 := Time.get_ticks_usec()
	for i in n_rep:
		MessageDecode.chart_image_gd(32, big_pal, big_px)
	var t1 := Time.get_ticks_usec()
	for i in n_rep:
		MessageDecode.chart_image(32, big_pal, big_px)
	var t2 := Time.get_ticks_usec()
	for i in n_rep:
		MessageDecode.tiles_from_runs_gd(runs)
	var t3 := Time.get_ticks_usec()
	for i in n_rep:
		MessageDecode.tiles_from_runs(runs)
	var t4 := Time.get_ticks_usec()
	print("chart_image 32x32: %.1f -> %.1f us; tiles_from_runs (40 runs): %.1f -> %.1f us (GDScript -> native, headless)" % [
		float(t1 - t0) / n_rep, float(t2 - t1) / n_rep, float(t3 - t2) / n_rep, float(t4 - t3) / n_rep])


func _gd_mv_unpack(list: Array, deltas: bool) -> PackedInt64Array:
	var out := PackedInt64Array()
	var unit := 0
	var proto := 0
	var x := 0
	var y := 0
	for rec in list:
		if rec is Array and rec.size() >= 4:
			var r: Array = rec
			if deltas:
				unit += int(r[0])
				proto += int(r[1])
				x += int(r[2])
				y += int(r[3])
			else:
				unit = int(r[0])
				proto = int(r[1])
				x = int(r[2])
				y = int(r[3])
			out.append(unit)
			out.append(proto)
			out.append(x)
			out.append(y)
			out.append(int(r[4]) if r.size() >= 5 else -1)
	return out


func _mv_list(n: int) -> Array:
	var list: Array = []
	for i in n:
		var r := rng.randi() % 20
		if r == 0:
			list.append([1, 2])  # too short
		elif r == 1:
			list.append(7)  # not a record
		elif r == 2:
			list.append([rng.randi_range(1, 500), 1, float(rng.randi_range(-9000, 9000)) + 0.75, 3.0, 2.5])
		elif r < 8:
			list.append([rng.randi_range(-3, 40), rng.randi_range(-1, 2), rng.randi_range(-300, 300), rng.randi_range(-300, 300)])
		else:
			list.append([rng.randi_range(-3, 40), rng.randi_range(-1, 2), rng.randi_range(-300, 300), rng.randi_range(-300, 300), rng.randi_range(-1, 999)])
	return list


func _ingest_parity() -> void:
	var nat: RefCounted = ClassDB.instantiate("MoversNative")
	for i in 400:
		var list := _mv_list(rng.randi_range(0, 60))
		for deltas in [false, true]:
			checks += 1
			if nat.mv_unpack(list, deltas) != _gd_mv_unpack(list, deltas):
				_fail("mv_unpack case %d deltas=%s" % [i, str(deltas)])
	for i in 200:
		var u32 := PackedInt32Array()
		var arr: Array = []
		for k in rng.randi_range(0, 80):
			var v := rng.randi_range(0, 9999)
			u32.append(v)
			arr.append(v if rng.randf() < 0.5 else float(v))
		var want := PackedInt64Array()
		var j := 0
		while j + 11 <= u32.size():
			want.append(u32[j])
			j += 11
		checks += 2
		if nat.rb_units(u32, 11) != want or nat.rb_units(arr, 11) != want:
			_fail("rb_units case %d" % i)
	var big := _mv_list(3000)
	var n_rep := 100
	var t0 := Time.get_ticks_usec()
	for i in n_rep:
		_gd_mv_unpack(big, true)
	var t1 := Time.get_ticks_usec()
	for i in n_rep:
		nat.mv_unpack(big, true)
	var t2 := Time.get_ticks_usec()
	print("mv JSON unpack, 3,000 records: %.0f -> %.0f us (GDScript walk -> mv_unpack; the per-record _update stays)" % [
		float(t1 - t0) / n_rep, float(t2 - t1) / n_rep])


func _bridge_with(reorder: bool, expected: int, held: Array, pending: Array, conn: bool) -> Object:
	var b: Object = BridgeScript.new()
	b.reliable_reorder = reorder
	b.nack_enabled = true
	b._expected_r = expected
	b._seq_connected = conn
	for h in held:
		b._reorder[h] = [{"r": h}, 0, 0]
	for p in pending:
		b._nack_pending[p] = 0
	return b


func _reorder_parity() -> void:
	for i in 600:
		var reorder := rng.randf() < 0.9
		var expected := rng.randi_range(1, 50)
		var held: Array = []
		if rng.randf() < 0.3:
			held.append(expected + rng.randi_range(1, 5))
		var pending: Array = []
		if rng.randf() < 0.5:
			pending.append(expected)
		var conn := rng.randf() < 0.85
		var t: String = ["mv", "bs", "dg", "welcome", "ents"][rng.randi() % 5]
		var d := {"t": t}
		var rr := rng.randi() % 6
		if rr != 0:
			d["r"] = expected + rng.randi_range(-3, 3) if rr < 5 else expected + 2000000
		var a: Object = _bridge_with(reorder, expected, held, pending, conn)
		var b: Object = _bridge_with(reorder, expected, held, pending, conn)
		var direct: bool = a._reorder_direct(d, t)
		checks += 1
		if direct:
			var res: Array = b._reorder_in(d, t, 5, 6)
			var ok: bool = res.size() == 1 and res[0][0] == d and res[0][1] == 5 and res[0][2] == 6
			if not ok or a.stats != b.stats or a._nack_pending != b._nack_pending or a._reorder != b._reorder \
					or a._reorder_high != b._reorder_high:
				_fail("_reorder_direct case %d t=%s d=%s" % [i, t, str(d)])
		a.free()
		b.free()


func _layer(n: String, native: bool, budget: bool, protos: ProtoDB, world: Node) -> Node:
	var l: Node = Movers.new()
	l.name = n
	l.protos = protos
	l.world = world
	l.native_ingest = native
	l.sim_budget = budget
	root.add_child(l)
	l.set_process(false)
	return l


func _state_of(m: Movers.Mover) -> Array:
	return [m.proto_id, m.fixed, m.target, m.from, m.to_tick, m.last_orient, m.sim, m.sim_state, m.sim_flags,
		m.sim_t0, m.sim_start, m.sim_end1, m.sim_end2, m.sim_t_arr1, m.sim_t_arr2, m.sim_err, m.sim_speed,
		m.sim_hover_still, m.sim_orbit_r, m.sim_orbit_rate, m.sim_orbit_phase, m.sim_heard_tick, m.height,
		m.node.position, m.recorded]


func _same_layers(a: Node, b: Node, what: String) -> void:
	checks += 1
	if a._movers.size() != b._movers.size() or a._sim_movers.size() != b._sim_movers.size():
		_fail("%s: mover counts %d/%d vs %d/%d" % [what, a._movers.size(), a._sim_movers.size(), b._movers.size(), b._sim_movers.size()])
		return
	for unit in a._movers:
		checks += 1
		if not b._movers.has(unit):
			_fail("%s: unit %d missing" % [what, unit])
			continue
		var sa := _state_of(a._movers[unit])
		var sb := _state_of(b._movers[unit])
		if sa != sb:
			_fail("%s: unit %d state %s vs %s" % [what, unit, str(sa).substr(0, 200), str(sb).substr(0, 200)])


## _ingest_native takes mv_ingest's fog list as either library gives it: float32 from an older one, float64 now
## (which keeps a unit number above 16,777,216).
func _fog_parity() -> void:
	var world := StubWorld.new()
	root.add_child(world)
	var l := _layer("Fog", true, false, ProtoDB.new(), world)
	var fog := StubFog.new()
	root.add_child(fog)
	l.fog = fog
	l._fogging = true
	for unit: int in [3000, 16777217]:
		var wide := unit > 16777216
		var m := Movers.Mover.new()
		m.unit = unit
		m.slot = l.records.alloc()
		l._movers[unit] = m
		var stub := StubNat.new()
		var list: Variant = PackedFloat32Array([unit, -1.0, 0.0])
		if wide:
			list = PackedFloat64Array([unit, -1.0, 0.0])
		stub.result = [PackedInt32Array(), PackedInt32Array(), list.slice(0, 0), list]
		l._mv_nat = stub
		l._ingest_native([], false)
		checks += 1
		if not m.fogged:
			_fail("fog: unit %d not hidden from a %s list" % [unit, "float64" if wide else "float32"])
		l._movers.erase(unit)


func _rb_list(units: int, round_no: int, as_packed: bool) -> Variant:
	var flat: Array = []
	for i in units:
		var unit := 2000 + i
		var state: int = [0, 0, 2, 3, 4, 1][(i + round_no) % 6]
		var flags: int = state | (8 if i % 7 == 0 else 0) | (32 if state == 0 and i % 3 == 0 else 0)
		var sx := (i % 50) * 256 + round_no * 300
		var sy := (i / 50) * 256 + 100
		flat.append_array([unit, 1 + (i % 2), 100 + round_no * 20, sx, sy, sx + 2000 + i, sy + 900, sx + 4000, sy - 700,
			(i * 37) % 1000, flags])
	if as_packed:
		var p := PackedInt32Array()
		p.append_array(PackedInt32Array(flat))
		return p
	return flat


func _layers_parity() -> void:
	var protos := ProtoDB.new()
	var names := ["logistic-robot", "construction-robot", "car"]
	for i in names.size():
		var p := ProtoDB.EntityProto.new()
		p.id = i + 1
		p.name = names[i]
		p.type = names[i]
		protos.entities[p.id] = p
	var world := StubWorld.new()
	root.add_child(world)
	var ref := _layer("Ref", false, false, protos, world)  # GDScript ingest, no budget (the old path)
	var nat := _layer("Nat", true, false, protos, world)  # native ingest
	var bud := _layer("Bud", true, true, protos, world)  # native ingest + sim budget
	Movers.sim_usec = 2000
	# mv: JSON with and without deltas, plain and with odd records.
	for step in 4:
		var list := _mv_list(rng.randi_range(40, 120))
		var deltas := step % 2 == 1
		var msg := {"t": "mv", "k": 100 + step * 3, "p": 2, "z": 1 if deltas else 0, "l": list}
		for l in [ref, nat, bud]:
			l.handle(msg.duplicate(true))
		_same_layers(ref, nat, "mv step %d (native ingest)" % step)
		_same_layers(ref, bud, "mv step %d (budget layer)" % step)
	# rb: packed and Array lists, a snapshot, a removal.
	var worst_off := 0
	var worst_on := 0
	var total_off := 0
	var total_on := 0
	for round_no in 6:
		var packed := round_no % 2 == 0
		var msg := {"t": "rb", "k": 300 + round_no * 5, "part": 1, "parts": 1, "snap": 1 if round_no == 3 else 0, "sm": 1000,
			"u": _rb_list(900 - round_no * 100, round_no, packed)}
		if round_no == 4:
			msg["g"] = [2000, 2001, 2002] if not packed else PackedInt32Array([2000, 2001, 2002])
		var t0 := Time.get_ticks_usec()
		ref.handle_robots(msg)
		var t1 := Time.get_ticks_usec()
		nat.handle_robots(msg)
		var t2 := Time.get_ticks_usec()
		bud.handle_robots(msg)
		var t3 := Time.get_ticks_usec()
		if round_no == 0:
			worst_off = t1 - t0  # the burst: 900 new robots in one message
			worst_on = t3 - t2
		total_off += t1 - t0
		total_on += t3 - t2
		_same_layers(ref, nat, "rb round %d (native ingest)" % round_no)
	checks += 1
	if bud.sim_deferred <= 0 or bud._sim_queue.is_empty():
		_fail("the budget layer deferred nothing (sim_deferred %d)" % bud.sim_deferred)
	# The queue drains frame by frame (a robot not yet updated keeps flying its last leg) and ends equal.
	var frames := 0
	var worst_frame := 0
	while not bud._sim_queue.is_empty() and frames < 100000:
		var t0 := Time.get_ticks_usec()
		bud._drain_sim()
		worst_frame = maxi(worst_frame, Time.get_ticks_usec() - t0)
		frames += 1
	checks += 1
	if not bud._sim_queue.is_empty() or bud._sim_queued != 0:
		_fail("the budget queue did not drain (%d waiting)" % bud._sim_queued)
	# A removal and a snapshot flush older waiting records first (they must not resurrect or overtake).
	_same_layers(ref, bud, "rb rounds (budget layer, drained)")
	print("rb burst of 900 new robots, the message's frame: %d us (no budget) / %d us (budget %d us); then draining, worst frame %d us over %d frames; sim_deferred %d" % [
		worst_off, worst_on, Movers.sim_usec, worst_frame, frames, bud.sim_deferred])
	# Removal and snapshot flushing with records waiting.
	var gone_msg := {"t": "rb", "k": 400, "part": 1, "parts": 1, "snap": 0, "sm": 1000, "u": _rb_list(300, 1, true)}
	ref.handle_robots(gone_msg)
	bud.handle_robots(gone_msg)
	var g_msg := {"t": "rb", "k": 405, "part": 1, "parts": 1, "snap": 1, "sm": 1000, "g": [2010, 2011], "u": _rb_list(100, 2, true)}
	ref.handle_robots(g_msg)
	bud.handle_robots(g_msg)
	while not bud._sim_queue.is_empty():
		bud._drain_sim()
	_same_layers(ref, bud, "removal + snapshot with records waiting")
	# A `g` removal with older records of the unit still queued: they are skipped (no robot comes back), later
	# records of the unit make it again, as the GDScript path.
	Movers.sim_usec = 1
	var m1 := {"t": "rb", "k": 500, "part": 1, "parts": 1, "snap": 0, "sm": 1000, "u": _rb_list(400, 0, true)}
	var m2 := {"t": "rb", "k": 505, "part": 1, "parts": 1, "snap": 0, "sm": 1000, "g": [2300, 2301, 2302, 2399], "u": PackedInt32Array()}
	var m3 := {"t": "rb", "k": 510, "part": 1, "parts": 1, "snap": 0, "sm": 1000, "u": _rb_list(310, 1, true)}
	for m in [m1, m2, m3]:
		ref.handle_robots(m)
		bud.handle_robots(m)
	checks += 1
	if bud._sim_queue.is_empty() or bud._sim_removed.is_empty():
		_fail("removal test: nothing queued or no removed set")
	while not bud._sim_queue.is_empty():
		bud._frame += 1
		bud._drain_sim()
	_same_layers(ref, bud, "removal with older records queued")
	# Sustained overload: 500 records every frame at a 1 us budget. No record waits past SIM_MAX_AGE frames and
	# no frame runs a huge backlog (the share rule, not one big drain).
	var over := _layer("Over", true, true, protos, world)
	var worst_age := 0
	var worst_ran := 0
	var prev_left := 0
	for f in 60:
		over._frame += 1
		over.handle_robots({"t": "rb", "k": 600 + f * 3, "part": 1, "parts": 1, "snap": 0, "sm": 1000, "u": _rb_list(500, f, true)})
		if not over._sim_queue.is_empty():
			worst_age = maxi(worst_age, over._frame - int(over._sim_queue[0][3]))
		var before: int = over._sim_queued
		over._drain_sim()
		worst_ran = maxi(worst_ran, before - over._sim_queued)
		prev_left = over._sim_queued
	checks += 2
	if worst_age > Movers.SIM_MAX_AGE:
		_fail("sustained overload: a record waited %d frames (max %d)" % [worst_age, Movers.SIM_MAX_AGE])
	if worst_ran > 1000:
		_fail("sustained overload: a frame ran %d records of a 500 a frame stream" % worst_ran)
	print("sustained overload (500 records a frame, 1 us budget, 60 frames): oldest waited %d frames, worst frame ran %d records, %d left" % [worst_age, worst_ran, prev_left])
	Movers.sim_usec = 2000
