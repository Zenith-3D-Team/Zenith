extends SceneTree
## --plumes-scan: the new (indexed, sliced) building scan picks the same emitters as the old one-frame walk on the
## same busy scene at 180 tiles (and 120 with every machine), and its worst single frame is far shorter.
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/plumes_scan_test.gd

const MachinePlumes := preload("res://scripts/fx/machine_plumes.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")

var _fails := 0


func _check(cond: bool, what: String) -> void:
	print(("ok   " if cond else "FAIL ") + what)
	if not cond:
		_fails += 1


class MockRec extends RefCounted:
	var unit := 0
	var proto_id := 0
	var pos := Vector2.ZERO
	var dir := 0
	var extra := {}


class MockAnimator extends RefCounted:
	var arm_working := {}


class MockChunk extends RefCounted:
	var entities := {}


class MockWorld extends RefCounted:
	signal entities_changed(chunk: Vector2i)
	var protos: ProtoDB = ProtoDB.new()
	var entities := {}
	var working := {}
	var chunks := {}
	var animator := MockAnimator.new()

	func working_near(_at: Vector2, _radius: float) -> Array:
		return working.keys()

	func tile_at(_x: int, _y: int) -> int:
		return 0


func _proto(w: MockWorld, id: int, n: String, t: String) -> void:
	var p := ProtoDB.EntityProto.new()
	p.id = id
	p.name = n
	p.type = t
	w.protos.entities[id] = p


func _add(w: MockWorld, unit: int, pid: int, pos: Vector2) -> MockRec:
	var r := MockRec.new()
	r.unit = unit
	r.proto_id = pid
	r.pos = pos
	w.entities[unit] = r
	var c := Vector2i(floori(pos.x / 32.0), floori(pos.y / 32.0))
	if not w.chunks.has(c):
		w.chunks[c] = MockChunk.new()
	(w.chunks[c] as MockChunk).entities[unit] = r
	return r


func _world() -> MockWorld:
	var w := MockWorld.new()
	w.protos.tile_names = PackedStringArray(["dirt-1"])
	w.protos.tile_colors = PackedColorArray([Color(0.45, 0.35, 0.25)])
	_proto(w, 1, "transport-belt", "transport-belt")
	_proto(w, 2, "boiler", "boiler")
	_proto(w, 3, "steam-engine", "generator")
	_proto(w, 4, "burner-mining-drill", "mining-drill")
	_proto(w, 5, "burner-inserter", "inserter")
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var unit := 1
	for cy in range(-12, 12):
		for cx in range(-12, 12):
			for _i in 220:
				var pos := Vector2((cx + rng.randf()) * 32.0, (cy + rng.randf()) * 32.0)
				var pid := 1
				var roll := rng.randf()
				if roll > 0.9:
					pid = 2
				elif roll > 0.86:
					pid = 3
				elif roll > 0.83:
					pid = 4
				elif roll > 0.81:
					pid = 5
				_add(w, unit, pid, pos)
				if pid != 1 and rng.randf() < 0.6:
					w.working[unit] = 1
				unit += 1
	return w


func _keys(p: MachinePlumes) -> Array:
	var k: Array = p._emitters.keys()
	k.sort()
	return k


## Scans on a fresh plumes node; returns [worst scan-call ms of the first scan, emitter keys, worst ms of a warm
## scan]. A scan call is `_scan` (old: the whole walk in one frame) or one `_scan_pump` a frame (new, 16 ms frames).
func _run(w: MockWorld, scan_new: bool, range_t: float, max_b: int) -> Array:
	MachinePlumes.scan_new = scan_new
	var p := MachinePlumes.new()
	root.add_child(p)
	p.step(w, Vector2.ZERO, 0.001)  # settings' own values, mesh
	p._emitters.clear()
	p._idx.clear()
	p._sc_active = false
	p._cfg_range = range_t
	p._cfg_max_buildings = max_b
	var worst := _scan_once(p, w, scan_new)
	var keys := _keys(p)
	var worst2 := _scan_once(p, w, scan_new)
	p.queue_free()
	return [worst, keys, worst2]


func _scan_once(p: MachinePlumes, w: MockWorld, scan_new: bool) -> float:
	var worst := 0.0
	if not scan_new:
		var t0 := Time.get_ticks_usec()
		p._scan(w, Vector2.ZERO)
		return float(Time.get_ticks_usec() - t0) / 1000.0
	p._scan_timer = 1.0
	for _i in 4000:
		var t1 := Time.get_ticks_usec()
		p._scan_pump(w, Vector2.ZERO, false)
		worst = maxf(worst, float(Time.get_ticks_usec() - t1) / 1000.0)
		if not p._sc_active:
			break
	return worst


func _initialize() -> void:
	MachinePlumes.SmokeStore.enabled = false  # (the client's own table: --smoke-data=old; the prototypes' smoke is smoke_source_test.gd's)
	MachinePlumes.enabled = true
	var w := _world()
	print("scene: %d entities" % w.entities.size())
	for cfg in [[180.0, 120], [180.0, 200], [120.0, 40]]:
		var rng_t: float = cfg[0]
		var mb: int = cfg[1]
		var o := _run(w, false, rng_t, mb)
		var n := _run(w, true, rng_t, mb)
		var tag := "range %d max %d" % [int(rng_t), mb]
		print("%s: old worst frame %.2f ms; new first-scan worst %.2f ms, warm worst %.2f ms; emitters old %d new %d" % [
			tag, o[0], n[0], n[2], (o[1] as Array).size(), (n[1] as Array).size()])
		_check((o[1] as Array).size() > 0, tag + ": old finds emitters")
		_check(o[1] == n[1], tag + ": new picks the same emitters as old")

	# A chunk's change is seen: a boiler added to a chunk and entities_changed -> it smokes.
	MachinePlumes.scan_new = true
	var p := MachinePlumes.new()
	root.add_child(p)
	p.step(w, Vector2.ZERO, 0.001)
	p._cfg_range = 180.0
	p._cfg_max_buildings = 5000
	p._emitters.clear()
	p._sc_active = false
	for _i in 400:
		p.step(w, Vector2.ZERO, 0.016)
	var before := p._emitters.size()
	_add(w, 999999, 2, Vector2(3.0, 3.0))
	w.working[999999] = 1
	w.entities_changed.emit(Vector2i(0, 0))
	for _i in 400:
		p.step(w, Vector2.ZERO, 0.016)
	_check(p._emitters.has("s:999999") and p._emitters.size() == before + 1, "a changed chunk's new boiler is picked up")
	p.queue_free()
	print("PLUMES SCAN FAILS: %d" % _fails)
	quit(1 if _fails > 0 else 0)
