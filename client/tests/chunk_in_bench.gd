extends Node
## Chunks streaming IN, per frame on the main thread (perf/stream-a): the recorded busy base
## (tools/bench/world_stream.py: 90 chunks, 25,700 entities, `art-src/check-logs/world_stream/busy.jsonl`)
## arrives all at once, as at a join or a far map jump, and world.gd's _process then drains it frame by
## frame with its usual slices. Prints each world part's total and worst frame (world.gd `prof`), the
## worst frames with their breakdown, and the chunk builds' counters (ChunkView.count).
##   godot --headless --audio-driver Dummy --path client --log-file <abs-log> res://tests/chunk_in_bench.tscn \
##       -- --input=<abs .jsonl> [--json=<abs out>] [--frames=600] [--chunk-apply-items=off]

const ChunkView := preload("res://scripts/world/chunk_view.gd")
const FarChunks := preload("res://scripts/world/far_chunks.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const FrameBudget := preload("res://scripts/world/frame_budget.gd")
const Probing := preload("res://scripts/debug/probing.gd")
const TestEnv := preload("res://tests/test_env.gd")

var _input := ""
var _json_out := ""
var _frames := 600
var _w: Node3D
var _last_prof := {}
var _totals := {}
var _worst := {}  # key -> [usec, frame]
var _frame_rows: Array = []  # [frame, world usec, {key: usec}]
var _frame := 0
var _drained_at := -1


func _ready() -> void:
	TestEnv.isolate("chunk_in_bench")
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--input="):
			_input = a.get_slice("=", 1)
		elif a.begins_with("--json="):
			_json_out = a.get_slice("=", 1)
		elif a.begins_with("--frames="):
			_frames = maxi(10, int(a.get_slice("=", 1)))
	_run.call_deferred()


func _run() -> void:
	var msgs: Array = []
	var f := FileAccess.open(_input, FileAccess.READ)
	if f == null:
		print("CHUNK_IN_BENCH FAIL: no input ", _input)
		get_tree().quit(1)
		return
	while not f.eof_reached():
		var line := f.get_line()
		if line.is_empty():
			continue
		var m: Variant = JSON.parse_string(line)
		if m is Dictionary:
			msgs.append(m)
	f.close()
	Probing.on = true
	Bridge.connected = true
	Bridge.world_ready = true
	var host := Node3D.new()
	add_child(host)
	# The chunks' middle, seen from above: the near ones build in full, the camera standing still.
	var cs: Array = []
	for m: Dictionary in msgs:
		if str(m.get("t", "")) == "chunk":
			cs.append(Vector2i(int(m.get("cx", 0)), int(m.get("cy", 0))))
	var mid := Vector2.ZERO
	for c: Vector2i in cs:
		mid += (Vector2(c) + Vector2(0.5, 0.5)) * 32.0
	mid /= maxf(1.0, cs.size())
	var cam := Camera3D.new()
	host.add_child(cam)
	cam.position = Vector3(mid.x, 60.0, mid.y + 40.0)
	cam.look_at(Vector3(mid.x, 0.0, mid.y))
	cam.current = true
	_w = load("res://scripts/world/world.gd").new()
	host.add_child(_w)
	_w._focus = mid
	_w.set_process(false)
	for m: Dictionary in msgs:
		if str(m.get("t", "")).ends_with("protos"):
			_w.handle(m)
	# Every chunk asked for (as the subscription does), then every message at once: the join's burst.
	var t0 := Time.get_ticks_usec()
	for c: Vector2i in cs:
		_w._spawn_chunk(c, [])
	var spawn_usec := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	var worst_msg := 0
	var worst_what := ""
	var top: Array = []  # [usec, what] of every message over 5 ms
	var idx := 0
	for m: Dictionary in msgs:
		var t := str(m.get("t", ""))
		if t == "chunk" or t == "ents":
			var tm := Time.get_ticks_usec()
			_w.handle(m)
			var d := Time.get_ticks_usec() - tm
			var what := "#%d %s %d,%d n=%d" % [idx, t, int(m.get("cx", 0)), int(m.get("cy", 0)), int(m.get("n", 0)) if t == "chunk" else (m.get("e", []) as Array).size()]
			if d > 5000:
				top.append([d, what])
			if d > worst_msg:
				worst_msg = d
				worst_what = what
		idx += 1
	var handle_usec := Time.get_ticks_usec() - t0
	print("chunk_in_bench: %d chunks spawned in %d us (%.1f us each); %d messages handled in %d us (worst %d us: %s)" % [cs.size(), spawn_usec, spawn_usec / maxf(1.0, cs.size()), msgs.size(), handle_usec, worst_msg, worst_what])
	top.sort_custom(func(a, b) -> bool: return int(a[0]) > int(b[0]))
	for e: Array in top.slice(0, 6):
		print("  message %6d us: %s" % [e[0], e[1]])
	_w.set_process(true)
	_last_prof = _w.prof.duplicate()
	for _i in _frames:
		await get_tree().process_frame
		_frame += 1
		_note_frame()
		if _drained_at < 0 and _w._dirty.is_empty() and _w._prep_jobs.is_empty() and _w._terrain_jobs.is_empty() and _w._pending.is_empty() and _w._partial.is_empty() and ModelLibrary.pending_count() == 0:
			_drained_at = _frame
		if _drained_at > 0 and _frame > _drained_at + 10:
			break
	_report()
	get_tree().quit(0)


func _note_frame() -> void:
	var now: Dictionary = _w.prof
	var row := {}
	var world_usec := 0
	for k in now:
		var d := int(now[k]) - int(_last_prof.get(k, 0))
		if d <= 0:
			continue
		row[k] = d
		_totals[k] = int(_totals.get(k, 0)) + d
		if d > int((_worst.get(k, [0, 0]) as Array)[0]):
			_worst[k] = [d, _frame]
		if k == "x_world_all":
			world_usec = d
	_last_prof = now.duplicate()
	_frame_rows.append([_frame, world_usec, row])


func _report() -> void:
	var worlds: Array = []
	for r: Array in _frame_rows:
		worlds.append(int(r[1]))
	worlds.sort()
	var n := worlds.size()
	var p := func(q: float) -> int: return int(worlds[clampi(int(floor(q * (n - 1))), 0, n - 1)]) if n > 0 else 0
	var over25 := 0
	var over10 := 0
	for u: int in worlds:
		if u > 25000:
			over25 += 1
		if u > 10000:
			over10 += 1
	print("chunk_in_bench: %d frames, drained at %d; world _process p50 %d us, p90 %d, p99 %d, max %d; over 10 ms %d, over 25 ms %d" % [n, _drained_at, p.call(0.5), p.call(0.9), p.call(0.99), worlds[n - 1] if n > 0 else 0, over10, over25])
	var keys: Array = _totals.keys()
	keys.sort_custom(func(a, b) -> bool: return int(_totals[a]) > int(_totals[b]))
	print("  part                      total ms   worst frame us (frame)")
	for k in keys:
		if str(k).begins_with("x_world_all"):
			continue
		var w: Array = _worst[k]
		print("  %-24s %9.1f   %7d (%d)" % [k, _totals[k] / 1000.0, w[0], w[1]])
	var rows := _frame_rows.duplicate()
	rows.sort_custom(func(a, b) -> bool: return int(a[1]) > int(b[1]))
	print("  worst frames:")
	for i in mini(8, rows.size()):
		var r: Array = rows[i]
		var parts: Array = []
		var d: Dictionary = r[2]
		var ks: Array = d.keys()
		ks.sort_custom(func(a, b) -> bool: return int(d[a]) > int(d[b]))
		for k in ks:
			if k == "x_world_all" or int(d[k]) < 200:
				continue
			parts.append("%s %d" % [k, d[k]])
			if parts.size() >= 6:
				break
		print("    frame %4d: %6d us  %s" % [r[0], r[1], ", ".join(parts)])
	var counts: Dictionary = Probing.counts.duplicate()
	counts.merge(ChunkView.counters)
	var ck: Array = counts.keys()
	ck.sort()
	var cparts: Array = []
	for k in ck:
		cparts.append("%s=%s" % [k, counts[k]])
	print("  counts: ", ", ".join(cparts))
	var pk: Array = Probing.prof.keys()
	pk.sort_custom(func(a, b) -> bool: return int(Probing.prof[a]) > int(Probing.prof[b]))
	var pparts: Array = []
	for k in pk.slice(0, 40):
		pparts.append("%s=%.1f" % [k, int(Probing.prof[k]) / 1000.0])
	print("  probing ms: ", ", ".join(pparts))
	if _json_out != "":
		var out := {"frames": n, "drained_at": _drained_at, "p50": p.call(0.5), "p90": p.call(0.9), "p99": p.call(0.99), "max": worlds[n - 1] if n > 0 else 0,
			"over10": over10, "over25": over25, "totals": _totals, "worst": _worst, "counts": counts}
		var fo := FileAccess.open(_json_out, FileAccess.WRITE)
		if fo != null:
			fo.store_string(JSON.stringify(out))
