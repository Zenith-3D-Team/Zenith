extends SceneTree
## Runs one scenario through BeltLinesNative (the Lines engine, v2) for tools/belt_live/lines_replay.py:
##
##   godot --headless --audio-driver Dummy --path client -s res://tests/belt_lines_v2_replay.gd -- <scenario.json> <out.json>
##
## The scenario (written by lines_replay.py): pieces and items as BeltLinesNative.build takes them, the start
## tick, the ticks to step, events ["put", t, piece, pos, uid, kind, stack], ["take", t, uid, piece],
## ["fg", t, piece, [uids]] (front_gone), ["fp", t, piece, [uid, piece, pos, ...]] (front_present),
## ["sc", t, unit, side, in_prio, out_prio, filter, mode] (set_side_config), "late"
## (0: every event queued before its tick; K: handed over K ticks after it, through the rewind window) and
## "window". Writes <out.json> (the ledger and block checks that failed, the final state hash, the engine's
## counters) and, on time only, <out.json>.bin: per tick an int64 count then [uid, piece, pos] that many (little
## endian). Headless; nothing is drawn.

const NativeLibrary := preload("res://scripts/native_library.gd")


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2 or not NativeLibrary.ensure() or not ClassDB.class_exists("BeltLinesNative"):
		push_error("usage: -- <scenario.json> <out.json> (and the native library)")
		quit(1)
		return
	var scen: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
	var eng: RefCounted = ClassDB.instantiate("BeltLinesNative")
	eng.set_window(int(scen.get("window", 32)))
	if eng.has_method("set_ring_seam"):
		eng.call("set_ring_seam", bool(scen.get("ring_seam", true)))  # (--ring-seam off: the plain walk at a ring's cut)
	var sets: Dictionary = scen.get("sets", {})  # (--set name=on|off: a static engine switch, e.g. tier_join_free)
	for k in sets:
		if eng.has_method("set_" + str(k)):
			eng.call("set_" + str(k), bool(sets[k]))
	var pieces := PackedInt64Array()
	for v in scen["pieces"]:
		pieces.append(int(v))
	var items := PackedInt64Array()
	for v in scen["items"]:
		items.append(int(v))
	var lines: int = eng.build(pieces, items, int(scen["tick"]))
	if scen.has("junctions"):
		# (lines_replay.py --predict, M2) splitter sides and side-loads predicted, each side from the model's turns
		var jf := PackedInt64Array()
		for v in scen["junctions"]:
			jf.append(int(v))
		eng.call("set_junctions", jf)
		for b in scen.get("bits", []):
			var si := int(eng.call("side_index", int(b[0]), int(b[1])))
			if si >= 0:
				eng.call("set_side_bits", si, int(b[2]), int(b[3]), true)
	var late := int(scen.get("late", 0))
	# events by tick
	var by_tick := {}
	for e in scen["events"]:
		var t := int(e[1])
		if not by_tick.has(t):
			by_tick[t] = []
		by_tick[t].append(e)
	var bin := FileAccess.open(args[1] + ".bin", FileAccess.WRITE) if late == 0 else null
	var ledger_fail := 0
	var blocks_fail := 0
	var ticks: Array = scen["ticks"]
	for tv in ticks:
		var t := int(tv)
		if late == 0:
			_add(eng, by_tick.get(t, []))
		eng.step_to(t)
		if late > 0:
			_add(eng, by_tick.get(t - late, []))
		else:
			var flat: PackedInt64Array = eng.items()
			var out := PackedInt64Array()
			out.resize(1 + flat.size() / 5 * 3)
			out[0] = flat.size() / 5
			var w := 1
			for q in range(0, flat.size(), 5):
				out[w] = flat[q]
				out[w + 1] = flat[q + 1]
				out[w + 2] = flat[q + 2]
				w += 3
			bin.store_buffer(out.to_byte_array())
		if not eng.ledger_ok():
			ledger_fail += 1
		if not eng.check_blocks():
			blocks_fail += 1
	if late > 0 and not ticks.is_empty():
		var last := int(ticks[ticks.size() - 1])
		for t in range(last - late + 1, last + 1):
			_add(eng, by_tick.get(t, []))
	if bin:
		bin.close()
	var res := {"ledger_fail": ledger_fail, "blocks_fail": blocks_fail, "lines": lines,
		"final_hash": str(eng.state_hash()), "stats": eng.stats()}
	var f := FileAccess.open(args[1], FileAccess.WRITE)
	f.store_string(JSON.stringify(res))
	f.close()
	quit(0)


func _add(eng: RefCounted, evs: Array) -> void:
	for e in evs:
		var kind: String = e[0]
		var t := int(e[1])
		match kind:
			"put":
				eng.put(t, int(e[2]), int(e[3]), int(e[4]), int(e[5]), int(e[6]))
			"take":
				eng.take(t, int(e[2]), int(e[3]))
			"fg":
				var u := PackedInt64Array()
				for v in e[3]:
					u.append(int(v))
				eng.front_gone(t, int(e[2]), u)
			"fp":
				var d := PackedInt64Array()
				for v in e[3]:
					d.append(int(v))
				eng.front_present(t, int(e[2]), d)
			"sc":
				# (lines_replay.py, inprio_measure.py's toggles) a splitter side's config changed mid-run
				var si := int(eng.call("side_index", int(e[2]), int(e[3])))
				if si >= 0:
					eng.call("set_side_config", si, int(e[4]), int(e[5]), int(e[6]), int(e[7]))
